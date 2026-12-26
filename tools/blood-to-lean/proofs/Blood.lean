/-!
What Blood's own operations mean, for the functions that `blood-to-lean` writes.

A proof about those functions is only as good as this file and the tool: Lean checks everything else. So each
definition here says one thing about Blood 0.0.20, and `check.sh` runs the same inputs through both.

* An `i64` is an `Int` and a `u64` is a `Nat`. Each operation checks its result against the 64 bits, as Blood does
  in every build. A theorem about all of `Int` holds for every `i64` there is.
* A `str` is a `String`. A `Vec`, a slice and an array are a `List`.
* A function gives `M T`: its value, or the trap that stops the program.
-/

namespace Blood

inductive Trap where
  | integerOverflow
  | divisionByZero
  | boundsCheck
deriving DecidableEq, Repr

abbrev M (α : Type) := Except Trap α

abbrev I64 := Int
abbrev U64 := Nat

/-- The arithmetic of a number type. -/
class Num (α : Type) where
  /-- A number written in the source. Blood has checked that the type can hold it. -/
  lit : Int → α
  add : α → α → M α
  sub : α → α → M α
  mul : α → α → M α
  div : α → α → M α
  rem : α → α → M α

export Num (lit add sub mul div rem)

/-- `x`, if 64 bits with a sign can hold it. -/
def i64 (x : Int) : M I64 :=
  if -9223372036854775808 ≤ x ∧ x < 9223372036854775808 then .ok x else .error .integerOverflow

/-- `x`, if 64 bits can hold it. -/
def u64 (x : Nat) : M U64 :=
  if x < 18446744073709551616 then .ok x else .error .integerOverflow

/-- `/` rounds toward zero, and `%` has the sign of its left side. The least number by `-1` traps for both. -/
instance : Num Int where
  lit n := n
  add a b := i64 (a + b)
  sub a b := i64 (a - b)
  mul a b := i64 (a * b)
  div a b := if b = 0 then .error .divisionByZero else i64 (a.tdiv b)
  rem a b := if b = 0 then .error .divisionByZero else (i64 (a.tdiv b)).map fun _ => a.tmod b

instance : Num Nat where
  lit n := n.toNat
  add a b := u64 (a + b)
  sub a b := if b ≤ a then .ok (a - b) else .error .integerOverflow
  mul a b := u64 (a * b)
  div a b := if b = 0 then .error .divisionByZero else .ok (a / b)
  rem a b := if b = 0 then .error .divisionByZero else .ok (a % b)

def neg (a : I64) : M I64 := i64 (-a)

/-- The magnitude, which for the least `i64` is no `i64`. -/
def abs (a : I64) : M I64 := if a < 0 then neg a else .ok a

def unsignedAbs (a : I64) : U64 := a.natAbs

/-- The same 64 bits, read without a sign. This never traps. -/
def toU64 (a : I64) : U64 := (a % 18446744073709551616).toNat

/-- The same 64 bits, read with a sign. This never traps. -/
def toI64 (a : U64) : I64 := (a : Int).bmod 18446744073709551616

def saturatingSub (a b : I64) : I64 :=
  if a - b < -9223372036854775808 then -9223372036854775808
  else if 9223372036854775807 < a - b then 9223372036854775807
  else a - b

/-- The square root, rounded down. -/
def isqrt (n : Nat) : Nat :=
  if h : n = 0 then 0
  else
    let r := 2 * isqrt (n / 4)
    if (r + 1) * (r + 1) ≤ n then r + 1 else r
termination_by n
decreasing_by omega

/-- `<` and its like. Pairs go by the first side, and then by the second. -/
class Order (α : Type) where
  lt : α → α → Bool

export Order (lt)

instance : Order Int := ⟨fun a b => decide (a < b)⟩
instance : Order Nat := ⟨fun a b => decide (a < b)⟩
instance {α β : Type} [Order α] [Order β] [BEq α] : Order (α × β) :=
  ⟨fun a b => lt a.1 b.1 || (a.1 == b.1 && lt a.2 b.2)⟩

def gt {α : Type} [Order α] (a b : α) : Bool := lt b a
def le {α : Type} [Order α] (a b : α) : Bool := !lt b a
def ge {α : Type} [Order α] (a b : α) : Bool := !lt a b

def min {α : Type} [Order α] (a b : α) : α := if lt b a then b else a
def max {α : Type} [Order α] (a b : α) : α := if lt a b then b else a

/-- The numbers of `a..b`. -/
class Counts (α : Type) where
  range : α → α → List α

export Counts (range)

instance : Counts Nat := ⟨fun a b => List.range' a (b - a)⟩
instance : Counts Int := ⟨fun a b => (List.range (b - a).toNat).map fun (k : Nat) => a + (k : Int)⟩

/-- `len` counts the bytes of a text, not its characters. -/
class Sized (α : Type) where
  len : α → U64

export Sized (len)

instance {α : Type} : Sized (List α) := ⟨List.length⟩
instance : Sized String := ⟨String.utf8ByteSize⟩

def isEmpty {α : Type} [Sized α] (a : α) : Bool := len a == 0

/-- `xs[i]` -/
def «at» {α : Type} (xs : List α) (i : U64) : M α :=
  match xs[i]? with
  | some x => .ok x
  | none => .error .boundsCheck

def contains {α : Type} [BEq α] (xs : List α) (x : α) : Bool := xs.contains x

/-- It stops at the first that holds. -/
def any {α : Type} : List α → (α → M Bool) → M Bool
  | [], _ => pure false
  | x :: xs, f => do if ← f x then pure true else any xs f

/-- `[f x for x in xs if ..]`, where `f` gives `none` for what is left out. -/
def each {α β : Type} : List α → (α → M (Option β)) → M (List β)
  | [], _ => pure []
  | x :: xs, f => do
    let y ← f x
    let ys ← each xs f
    pure (y.toList ++ ys)

/-- What `"$x"` shows. -/
class Text (α : Type) where
  text : α → String

export Text (text)

instance : Text String := ⟨id⟩
instance : Text Int := ⟨toString⟩
instance : Text Nat := ⟨toString⟩

/-- Some text for each value. No proof can say more of it than that. -/
opaque jsonEncode {α : Type} (a : α) : String

end Blood
