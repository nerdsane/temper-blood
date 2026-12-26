import Model

/-- `lean --run Turns.lean <flights|policies> <from> <to>`: what the Lean says of each turn, or `trap`. -/
unsafe def main : List String → IO UInt32
  | [what, first, last] => do
    -- The policy never looks into the pool of expressions, so any value will do for it.
    let pool : temper_ir.ExprPool := unsafeCast ()
    for turn in List.range' first.toNat! (last.toNat! + 1 - first.toNat!) do
      let said := if what == "flights" then compare.flight turn else compare.policy turn pool
      IO.println (match said with | .ok text => text | .error _ => "trap")
    pure 0
  | _ => pure 2
