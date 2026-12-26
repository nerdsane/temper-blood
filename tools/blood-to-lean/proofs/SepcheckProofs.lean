import Sepcheck

/-!
What is proved of the separation check, `apps/sydney-atc/sepcheck`, which runs as WebAssembly in front of every
clearance of the Sydney ATC app.

`approved_is_separated` is the one that matters: a clearance that `check` approves keeps 5 nm or 1,000 ft from all
traffic and all active clearances, and 3,000 ft above the ground, at each of the 21 steps.
-/

open sepcheck

namespace SepcheckProofs

-- ## What it is for a step to give a value

theorem bind_ok {α β : Type} {m : Blood.M α} {f : α → Blood.M β} {r : β} :
    (m >>= f) = .ok r ↔ ∃ a, m = .ok a ∧ f a = .ok r := by
  cases m with
  | error e => simp [bind, Except.bind]
  | ok a => simp [bind, Except.bind]

theorem pure_eq {α : Type} {a r : α} : (pure a : Blood.M α) = .ok r ↔ a = r := by simp [pure, Except.pure]

theorem i64_ok {x r : Int} :
    Blood.i64 x = .ok r ↔ (-9223372036854775808 ≤ x ∧ x < 9223372036854775808) ∧ x = r := by
  unfold Blood.i64
  split <;> rename_i h
  · simp [h]
  · exact ⟨fun e => by simp at e, fun e => absurd e.1 h⟩

theorem u64_ok {x r : Nat} : Blood.u64 x = .ok r ↔ x < 18446744073709551616 ∧ x = r := by
  unfold Blood.u64
  split <;> rename_i h
  · simp [h]
  · exact ⟨fun e => by simp at e, fun e => absurd e.1 h⟩

theorem add_int {a b r : Int} : Blood.add a b = .ok r ↔ (-9223372036854775808 ≤ a + b ∧ a + b < 9223372036854775808) ∧ a + b = r := i64_ok
theorem sub_int {a b r : Int} : Blood.sub a b = .ok r ↔ (-9223372036854775808 ≤ a - b ∧ a - b < 9223372036854775808) ∧ a - b = r := i64_ok
theorem mul_int {a b r : Int} : Blood.mul a b = .ok r ↔ (-9223372036854775808 ≤ a * b ∧ a * b < 9223372036854775808) ∧ a * b = r := i64_ok
theorem add_nat {a b r : Nat} : Blood.add a b = .ok r ↔ a + b < 18446744073709551616 ∧ a + b = r := u64_ok
theorem mul_nat {a b r : Nat} : Blood.mul a b = .ok r ↔ a * b < 18446744073709551616 ∧ a * b = r := u64_ok

theorem abs_ok {a r : Int} : Blood.abs a = .ok r ↔ -9223372036854775808 < a ∧ (a.natAbs : Int) = r := by
  unfold Blood.abs Blood.neg
  by_cases h : a < (0 : Int)
  · rw [ite_eq_left h, i64_ok]
    have e : (a.natAbs : Int) = -a := by omega
    rw [e]; omega
  · rw [ite_eq_right h, Except.ok.injEq]
    have e : (a.natAbs : Int) = a := by omega
    rw [e]; exact ⟨fun h => ⟨by omega, h⟩, And.right⟩

-- ## The gap between two aircraft

/-- What a gap measures: the square of the distance over the ground, and the difference in height. -/
theorem gap_ok {a b : Path} {ta tb : Int} {g : Gap} (h : gap_between a ta b tb = .ok g) :
    ∃ ha hb : Int, a.alt60_at ta = .ok ha ∧ b.alt60_at tb = .ok hb ∧
      g.ground_sq = ((a.x + a.vx * ta) - (b.x + b.vx * tb)).natAbs * ((a.x + a.vx * ta) - (b.x + b.vx * tb)).natAbs +
        ((a.y + a.vy * ta) - (b.y + b.vy * tb)).natAbs * ((a.y + a.vy * ta) - (b.y + b.vy * tb)).natAbs ∧
      g.height60 = (ha - hb).natAbs := by
  simp only [gap_between, bind_ok, pure_eq, add_int, sub_int, mul_int, add_nat, mul_nat, abs_ok] at h
  obtain ⟨_, ⟨_, rfl⟩, _, ⟨_, rfl⟩, _, ⟨_, rfl⟩, _, ⟨_, rfl⟩, _, ⟨_, rfl⟩, _, ⟨_, rfl⟩, _, ⟨_, rfl⟩, _, ⟨_, rfl⟩, _, ⟨_, rfl⟩,
    _, ⟨_, rfl⟩, _, ⟨_, rfl⟩, _, ⟨_, rfl⟩, _, ⟨_, rfl⟩, ha, h1, hb, h2, _, ⟨_, rfl⟩, _, ⟨_, rfl⟩, rfl⟩ := h
  exact ⟨ha, hb, h1, h2, rfl, rfl⟩

theorem root_bound {n : Nat} (h : n * n < 18446744073709551616) : n < 4294967296 := by
  refine Nat.lt_of_not_le fun hn => ?_
  have := Nat.mul_le_mul hn hn
  omega

/-- **Symmetry**, one way round. -/
theorem gap_swaps {a b : Path} {ta tb : Int} {g : Gap} (h : gap_between a ta b tb = .ok g) :
    gap_between b tb a ta = .ok g := by
  simp only [gap_between, bind_ok, pure_eq, add_int, sub_int, mul_int, add_nat, mul_nat, abs_ok, Blood.unsignedAbs] at h ⊢
  obtain ⟨_, ⟨r1, rfl⟩, _, ⟨r2, rfl⟩, _, ⟨r3, rfl⟩, _, ⟨r4, rfl⟩, _, ⟨r5, rfl⟩, _, ⟨r6, rfl⟩, _, ⟨r7, rfl⟩, _, ⟨r8, rfl⟩,
    _, ⟨r9, rfl⟩, _, ⟨r10, rfl⟩, _, ⟨r11, rfl⟩, _, ⟨r12, rfl⟩, _, ⟨r13, rfl⟩, ha, h1, hb, h2, _, ⟨r14, rfl⟩, _, ⟨r15, rfl⟩, rfl⟩ := h
  have b1 := root_bound r11
  have b2 := root_bound r12
  have sw : ∀ x y : Int, (x - y).natAbs = (y - x).natAbs := by intro x y; omega
  rw [sw (a.x + _)] at r11 r13 b1
  rw [sw (a.y + _)] at r12 r13 b2
  refine ⟨_, ⟨r3, rfl⟩, _, ⟨r4, rfl⟩, _, ⟨r1, rfl⟩, _, ⟨r2, rfl⟩, _, ⟨by omega, rfl⟩, _, ⟨r8, rfl⟩, _, ⟨r9, rfl⟩, _, ⟨r6, rfl⟩,
    _, ⟨r7, rfl⟩, _, ⟨by omega, rfl⟩, _, ⟨r11, rfl⟩, _, ⟨r12, rfl⟩, _, ⟨r13, rfl⟩, hb, h2, ha, h1, _, ⟨by omega, rfl⟩,
    _, ⟨by omega, rfl⟩, ?_⟩
  rw [sw (a.x + _), sw (a.y + _), sw ha hb]

/-- **Symmetry.** It makes no difference which of two aircraft is asked about. -/
theorem gap_symmetric (a b : Path) (ta tb : Int) (g : Gap) :
    gap_between a ta b tb = .ok g ↔ gap_between b tb a ta = .ok g := ⟨gap_swaps, gap_swaps⟩

/-- What `is_safe` means in miles and feet: 5 nautical miles of 3,600,000 units each, or 1,000 feet of 60. -/
theorem safe_iff (g : Gap) :
    g.is_safe = .ok true ↔ (5 * 3600000) * (5 * 3600000) ≤ g.ground_sq ∨ 1000 * 60 ≤ g.height60 := by
  simp only [Gap.is_safe, pure_eq, Blood.ge, Bool.or_eq_true, Bool.not_eq_true']
  exact or_congr (decide_eq_false_iff_not.trans Nat.not_lt) (decide_eq_false_iff_not.trans Int.not_lt)

theorem safe_total (g : Gap) : ∃ b, g.is_safe = .ok b := ⟨_, rfl⟩

/-- **Two aircraft at one point always alert.** -/
theorem zero_distance_alerts (a b : Path) (ta tb : Int) (g : Gap)
    (hx : a.x + a.vx * ta = b.x + b.vx * tb) (hy : a.y + a.vy * ta = b.y + b.vy * tb)
    (hz : a.alt60_at ta = b.alt60_at tb) (h : gap_between a ta b tb = .ok g) : g.is_safe = .ok false := by
  obtain ⟨ha, hb, h1, h2, h3, h4⟩ := gap_ok h
  have he : ha = hb := by rw [h1, h2] at hz; exact Except.ok.inj hz
  obtain ⟨s, hs⟩ := safe_total g
  cases s with
  | false => exact hs
  | true =>
    have := (safe_iff g).1 hs
    rw [h3, h4, hx, hy, he] at this
    simp at this

/-- **Threshold monotonicity.** More distance and more height never turn a safe gap into an unsafe one. -/
theorem more_room_stays_safe (g g' : Gap) (hd : g.ground_sq ≤ g'.ground_sq) (hh : g.height60 ≤ g'.height60)
    (h : g.is_safe = .ok true) : g'.is_safe = .ok true := by
  rw [safe_iff] at h ⊢
  exact h.imp (Nat.le_trans · hd) (Int.le_trans · hh)

-- ## Loops

/-- What a loop leaves true, and what its end says of each turn. `Ok` is read from the end back: if a turn's end is
`Ok`, so was its beginning, and what it looked at was `Good`. -/
theorem loop_rule {α σ : Type} {f : α → σ → Blood.M (ForInStep σ)} (Inv Ok : σ → Prop) (Good : α → Prop) (xs : List α)
    (turn : ∀ x ∈ xs, ∀ st r, Inv st → f x st = .ok r → ∃ st', r = .yield st' ∧ Inv st' ∧ (Ok st' → Ok st ∧ Good x)) :
    ∀ init r, Inv init → forIn xs init f = .ok r → Inv r ∧ (Ok r → Ok init ∧ ∀ x ∈ xs, Good x) := by
  induction xs with
  | nil =>
    intro init r hi h
    have : init = r := by simpa [pure, Except.pure] using h
    subst this
    exact ⟨hi, fun ho => ⟨ho, by simp⟩⟩
  | cons x xs ih =>
    intro init r hi h
    rw [List.forIn_cons, bind_ok] at h
    obtain ⟨step, hs, hr⟩ := h
    obtain ⟨st', rfl, hi', hb⟩ := turn x (by simp) init step hi hs
    obtain ⟨hir, hor⟩ := ih (fun y hy => turn y (by simp [hy])) st' r hi' hr
    refine ⟨hir, fun ho => ?_⟩
    obtain ⟨h1, h2⟩ := hor ho
    obtain ⟨h3, h4⟩ := hb h1
    exact ⟨h3, by simpa using ⟨h4, h2⟩⟩

/-- A list built from another has something of each. -/
theorem each_ok {α β : Type} {g : α → Blood.M β} (xs : List α) :
    ∀ ys, Blood.each xs (fun x => g x >>= fun y => pure (some y)) = .ok ys →
      ys.length = xs.length ∧ ∀ (j : Nat) (x : α), xs[j]? = some x → ∃ y : β, ys[j]? = some y ∧ g x = .ok y := by
  induction xs with
  | nil => intro ys h; simp [Blood.each, pure, Except.pure] at h; subst h; simp
  | cons x xs ih =>
    intro ys h
    simp only [Blood.each, bind_ok, pure_eq] at h
    obtain ⟨_, ⟨y, hy, rfl⟩, rest, hr, rfl⟩ := h
    obtain ⟨hl, hj⟩ := ih rest hr
    refine ⟨by simp [hl], ?_⟩
    intro j z hz
    cases j with
    | zero => simp at hz; subst hz; exact ⟨y, by simp, hy⟩
    | succ j => simpa using hj j z (by simpa using hz)

theorem at_ok {α : Type} {xs : List α} {i : Nat} {x : α} : Blood.at xs i = .ok x ↔ xs[i]? = some x := by
  unfold Blood.at; cases xs[i]? <;> simp

-- ## What the sweep counts

def losses (s : Sweep) : Int := s.violations

theorem count_adds {s s' : Sweep} {k : Int} (h : s.count k = .ok s') : losses s' = losses s + 1 := by
  simp only [Sweep.count, bind_ok, add_int, Blood.lit] at h
  obtain ⟨_, ⟨_, rfl⟩, h⟩ := h
  split at h <;> simp only [pure_eq] at h <;> subst h <;> rfl

theorem conflict_adds {s s' : Sweep} {k : Int} {w : String} {src : Source} (h : s.conflict k w src = .ok s') :
    losses s' = losses s + 1 := by
  simp only [Sweep.conflict, bind_ok] at h
  obtain ⟨c, hc, h⟩ := h
  rw [← count_adds hc]
  (repeat' split at h) <;> rw [pure_eq] at h <;> subst h <;> rfl

theorem measure_keeps {s s' : Sweep} {k : Int} {g : Gap} {w : String} {src : Source}
    (h : s.measure k g w src = .ok s') : losses s' = losses s := by
  have keep : ∀ b : Bool, (if (!b) = true then pure s else pure { s with
      least := some g, closest_with := w, closest_source := src, closest_step := k } : Blood.M Sweep) = .ok s' →
      losses s' = losses s := by
    intro b h
    cases b <;> simp [pure_eq] at h <;> subst h <;> rfl
  simp only [Sweep.measure] at h
  split at h <;> simp only [bind_ok] at h
  · obtain ⟨_, _, _, _, b, _, h⟩ := h; exact keep b h
  · obtain ⟨b, _, h⟩ := h; exact keep b h

/-- What a scan of the traffic leaves true at every turn: it counts up from zero, and it stops looking for a
conflict only once it has counted one. -/
def Counted (st : Sweep × Bool) : Prop := 0 ≤ losses st.1 ∧ (st.2 = false → 1 ≤ losses st.1)

theorem one_turn {β : Type} {s m : Sweep} {clear safe : Bool} {gap : Gap} {k : Int} {w : String} {src : Source}
    {name : Blood.M (String × β)} {r : ForInStep (Sweep × Bool)} (hi : Counted (s, clear))
    (hm : s.measure k gap w src = .ok m) (hs : gap.is_safe = .ok safe)
    (h : (if (!safe && clear) = true then (do
        let n ← name
        let c ← m.conflict k n.1 src
        pure (ForInStep.yield (c, false))) else pure (ForInStep.yield (m, clear))) = .ok r) :
    ∃ st', r = .yield st' ∧ Counted st' ∧ (losses st'.1 = 0 → losses s = 0 ∧ gap.is_safe = .ok true) := by
  have hk := measure_keeps hm
  obtain ⟨h0, h1⟩ := hi
  dsimp only at h0 h1
  cases safe <;> cases clear <;> simp only [Bool.not_false, Bool.not_true, Bool.and_true, Bool.and_false,
    reduceIte, Bool.false_eq_true, bind_ok, pure_eq] at h
  · subst h
    have := h1 rfl
    exact ⟨_, rfl, ⟨by dsimp only; omega, fun _ => by dsimp only; omega⟩, fun e => by dsimp only at e; omega⟩
  · obtain ⟨_, _, c, hc, rfl⟩ := h
    have := conflict_adds hc
    exact ⟨_, rfl, ⟨by dsimp only; omega, fun _ => by dsimp only; omega⟩, fun e => by dsimp only at e; omega⟩
  · subst h
    have := h1 rfl
    exact ⟨_, rfl, ⟨by dsimp only; omega, fun _ => by dsimp only; omega⟩, fun e => by dsimp only at e; omega⟩
  · subst h
    exact ⟨_, rfl, ⟨by dsimp only; omega, fun e => by simp at e⟩, fun e => ⟨by dsimp only at e; omega, hs⟩⟩

-- ## The theorem

/-- 5 nm over the ground or 1,000 ft in height, between `a` at `ta` and `b` at `tb`. Written in whole numbers of
any size, with nothing taken from the code but where an aircraft is: 3,600,000 units are a mile, and 60 a foot. -/
def Apart (a : Path) (ta : Int) (b : Path) (tb : Int) : Prop :=
  let dx : Int := (a.x + a.vx * ta) - (b.x + b.vx * tb)
  let dy : Int := (a.y + a.vy * ta) - (b.y + b.vy * tb)
  ∃ ha hb : Int, a.alt60_at ta = .ok ha ∧ b.alt60_at tb = .ok hb ∧
    ((5 * 3600000) * (5 * 3600000) ≤ dx * dx + dy * dy ∨ ha - hb ≥ 1000 * 60 ∨ hb - ha ≥ 1000 * 60)

theorem apart_of_safe {a b : Path} {ta tb : Int} {g : Gap} (h : gap_between a ta b tb = .ok g)
    (hs : g.is_safe = .ok true) : Apart a ta b tb := by
  obtain ⟨ha, hb, h1, h2, h3, h4⟩ := gap_ok h
  refine ⟨ha, hb, h1, h2, ?_⟩
  rcases (safe_iff g).1 hs with hd | hh
  · left
    rw [h3] at hd
    have := Int.ofNat_le.2 hd
    rw [Int.natCast_add, Int.natAbs_mul_self, Int.natAbs_mul_self] at this
    exact this
  · right
    rw [h4] at hh
    have hh : (1000 * 60 : Int) ≤ ((ha - hb).natAbs : Int) := hh
    omega

/-- What a clearance must keep at one moment, `t` seconds after the traffic picture was taken. -/
structure Separated (path : Path) (i : Input) (t : Int) : Prop where
  above_floor : ∃ h : Int, path.alt60_at t = .ok h ∧ 3000 * 60 ≤ h
  from_traffic : ∀ x ∈ i.others, ∃ q, x.2.path = .ok q ∧ Apart path t q t
  from_clearances : ∀ x ∈ i.active, ∃ q, x.2.path = .ok q ∧ Apart path t q (i.picture_s - x.2.t0 + t)

theorem mem_places {n j : Nat} (h : j < n) : j ∈ Blood.range (Blood.lit 0 : Nat) n := by
  show j ∈ List.range' 0 (n - 0)
  rw [List.mem_range'_1]; omega

theorem mem_steps : ∀ k : Nat, k < 21 → (k : Int) ∈ Blood.range (Blood.lit 0) STEPS := by decide

theorem follow_separates {p : Path} {i : Input} {age : Int} {s : Sweep} (h : follow p i age = .ok s)
    (hs : losses s = 0) : ∀ k : Nat, k < 21 → Separated p i (age + 15 * k) := by
  simp only [follow, bind_ok, pure_eq] at h
  obtain ⟨os, ho, cs, hc, s', h, rfl⟩ := h
  obtain ⟨lo, ho⟩ := each_ok _ _ ho
  obtain ⟨lc, hc⟩ := each_ok _ _ hc
  refine fun k hk => ((loop_rule (fun s => 0 ≤ losses s) (fun s => losses s = 0)
    (fun k => Separated p i (age + 15 * k)) _ ?_ _ _ (by decide) h).2 hs).2 k (mem_steps k hk)
  clear h hs hk k
  intro k _ s r hi h
  simp only [bind_ok] at h
  obtain ⟨t', ht', t, ht, z, hz, h⟩ := h
  have e : t = age + 15 * k := by rw [← (add_int.1 ht).2, ← (mul_int.1 ht').2]; rfl
  rw [← e]
  -- Either way, `c` is the count once the floor has been looked at.
  split at h <;> rename_i low <;> simp only [bind_ok, pure_eq] at h
  case' isTrue =>
    obtain ⟨c, hcount, h⟩ := h
    have up := count_adds hcount
    have start : 0 ≤ losses c ∧ (losses c = 0 → losses s = 0 ∧ 3000 * 60 ≤ z) := by
      change losses c = losses s + 1 at up
      omega
  case' isFalse =>
    generalize hcount : ({ s with lowest60 := Blood.min s.lowest60 z } : Sweep) = c at h
    have start : 0 ≤ losses c ∧ (losses c = 0 → losses s = 0 ∧ 3000 * 60 ≤ z) := by
      subst hcount
      exact ⟨hi, fun h => ⟨h, Int.not_lt.1 (of_decide_eq_false (Bool.eq_false_iff.2 low))⟩⟩
  all_goals
    obtain ⟨r1, h1, r2, h2, rfl⟩ := h
    have traffic := loop_rule Counted (fun st => losses st.1 = 0)
      (fun j => ∃ q gap, os[j]? = some q ∧ gap_between p t q t = .ok gap ∧ gap.is_safe = .ok true) _ (by
        intro j _ st r hi h
        simp only [bind_ok] at h
        obtain ⟨q, hq, gap, hg, n, hn, m, hm, safe, hs, h⟩ := h
        obtain ⟨st', h1, h2, h3⟩ := one_turn hi hm hs h
        exact ⟨st', h1, h2, fun h => ⟨(h3 h).1, q, gap, at_ok.1 hq, hg, (h3 h).2⟩⟩) (c, true) r1 ⟨start.1, fun e => nomatch e⟩ h1
    have clearances := loop_rule Counted (fun st => losses st.1 = 0)
      (fun j => ∃ q, ∃ c : String × Cleared, ∃ gap, cs[j]? = some q ∧ i.active[j]? = some c ∧
        gap_between p t q (i.picture_s - c.2.t0 + t) = .ok gap ∧ gap.is_safe = .ok true) _ (by
        intro j _ st r hi h
        simp only [bind_ok] at h
        obtain ⟨q, hq, c, hc, d, hd, u, hu, gap, hg, n, hn, m, hm, safe, hs, h⟩ := h
        obtain ⟨st', h1, h2, h3⟩ := one_turn hi hm hs h
        rw [← (add_int.1 hu).2, ← (sub_int.1 hd).2] at hg
        exact ⟨st', h1, h2, fun h => ⟨(h3 h).1, q, c, gap, at_ok.1 hq, at_ok.1 hc, hg, (h3 h).2⟩⟩) (r1.1, true) r2
          ⟨traffic.1.1, fun e => nomatch e⟩ h2
    refine ⟨_, rfl, clearances.1.1, fun h => ?_⟩
    obtain ⟨h1, good_c⟩ := clearances.2 h
    obtain ⟨h1, good_o⟩ := traffic.2 h1
    obtain ⟨h1, high⟩ := start.2 h1
    refine ⟨h1, ⟨z, hz, high⟩, fun x hx => ?_, fun x hx => ?_⟩
    · obtain ⟨j, hj⟩ := List.mem_iff_getElem?.1 hx
      obtain ⟨q, hq, hp⟩ := ho j x hj
      obtain ⟨q', gap, hq', hg, safe⟩ := good_o j (mem_places (List.getElem?_eq_some_iff.1 hq).1)
      cases hq.symm.trans hq'
      exact ⟨q, hp, apart_of_safe hg safe⟩
    · obtain ⟨j, hj⟩ := List.mem_iff_getElem?.1 hx
      obtain ⟨q, hq, hp⟩ := hc j x hj
      obtain ⟨q', x', gap, hq', hx', hg, safe⟩ := good_c j (mem_places (List.getElem?_eq_some_iff.1 hq).1)
      cases hq.symm.trans hq'
      cases hj.symm.trans hx'
      exact ⟨q, hp, apart_of_safe hg safe⟩

theorem refusal_refuses {i : Input} {n : Int} {src : Source} {why : String} {a : Answer}
    (h : refusal i n src why = .ok a) : a.approved = false := by
  simp only [refusal, bind_ok, pure_eq] at h
  obtain ⟨_, _, rfl⟩ := h
  rfl

/-- The path an answer writes down, which is what the app stores as the clearance. -/
def written (a : Answer) : Path :=
  { x := a.x, y := a.y, vx := a.vx, vy := a.vy, alt60 := a.alt60, rate := a.rate, target60 := a.target60,
    has_target := a.has_target }

/-- **The safety of an approval.** Take any input at all, and suppose `check` answers and approves. Then the path it
writes down is the one the clearance asks for, and at each of the 21 moments from the picture's age on, 15 s apart,
an aircraft on it is at 3,000 ft or higher, and 5 nm or 1,000 ft from every other aircraft in the picture and from
every active clearance. -/
theorem approved_is_separated {i : Input} {a : Answer} (h : check i = .ok a) (ha : a.approved = true) :
    (∃ priority, cleared_path i priority = .ok (.ok (written a, a.age_s))) ∧
      ∀ k : Nat, k < 21 → Separated (written a) i (a.age_s + 15 * k) := by
  simp only [check, bind_ok] at h
  obtain ⟨c, hc, h⟩ := h
  split at h
  · rename_i it
    simp only [bind_ok] at h
    obtain ⟨_, hit, s, hs, d, hd, low, _, h⟩ := h
    cases (pure_eq.1 hit)
    have fields : a.approved = (s.violations == Blood.lit 0) ∧ written a = it.1 ∧ a.age_s = it.2 := by
      split at h
      case' h_1 =>
        simp only [bind_ok] at h
        obtain ⟨_, _, _, _, _, _, _, _, h⟩ := h
      all_goals
        split at h <;> simp only [bind_ok, pure_eq] at h
        case' isTrue => obtain ⟨_, _, h⟩ := h
        all_goals
          subst h
          exact ⟨rfl, rfl, rfl⟩
    obtain ⟨h1, h2, h3⟩ := fields
    rw [h2, h3]
    rw [h1] at ha
    exact ⟨⟨_, hc⟩, follow_separates hs (eq_of_beq ha)⟩
  · rw [refusal_refuses h] at ha
    cases ha

-- ## The theorems are about something: `check` does approve, and does refuse

/-- An aircraft at 6,000 ft going east at 240 kt. -/
def own : Plane := { x := 0, y := 0, alt := 6000, vx := 240000, vy := 0, rate := 0, squawk := 0, gs := 240000, trk := 90 }

/-- It asks for 5,000 ft, with one other aircraft `miles` ahead of it at 5,000 ft that goes as it does. -/
def asked (miles : Int) : Input :=
  { age_ms := 2000, picture_s := 1000, callsign := "QF1", role := "APP", source := "agent", alt := 5000, hdg := -1, spd := -1,
    own := some own, others := [("QF2", { own with x := miles * 3600000, alt := 5000 })], active := [],
    emergency := false, emergency_cs := "", clr_version := 0 }

/-- One that goes the other way comes under 5 nm only at the last step, 302 s after the picture. -/
def lateMeeting : Input :=
  { asked 5 with others := [("QF2", { own with x := 156000000, vx := -240000, alt := 5000 })] }

/-- What another aircraft was cleared for 100 s ago: to climb from 6,000 ft at 1,500 ft a minute. -/
def climb : Cleared :=
  { callsign := "QF2", role := "APP", x := -24000000, y := 0, alt60 := 360000, vx := 240000, vy := 0, rate := 1500,
    target60 := 0, has_target := false, t0 := 900, «until» := 1200 }

/-- It stays as it is, at 6,000 ft, with that aircraft right above it and by now 2,550 ft higher. -/
def climbedAway : Input := { asked 5 with alt := -1, others := [], active := [("QF2", climb)] }

/-- It goes down from 3,500 ft at 500 ft a minute, with nobody near. -/
def sinking : Input := { asked 5 with alt := -1, others := [], own := some { own with alt := 3500, rate := -500 } }

def answers (i : Input) : Option Bool := match check i with | .ok a => some a.approved | .error _ => none

example : answers (asked 5) = some true := by decide +kernel
example : answers (asked 4) = some false := by decide +kernel
example : answers (asked 0) = some false := by decide +kernel
example : answers lateMeeting = some false := by decide +kernel
example : answers climbedAway = some true := by decide +kernel
example : answers sinking = some false := by decide +kernel

end SepcheckProofs
