import Policy

/-!
What is proved of the policy's one rule, `decide` in `pkg/policy/eval.blood`, and so of every decision that goes by it.

`decide_is_verdict` says what `decide` comes to for any app, caller and past. The rest follows from that.
-/

open temper_ir temper_policy

namespace PolicyProofs

/-- What a check comes to. One that trapped has not said yes. -/
def yes (m : Blood.M Bool) : Bool := match m with | .ok b => b | .error _ => false

@[simp] theorem yes_ok (b : Bool) : yes (.ok b) = b := rfl
@[simp] theorem yes_pure (b : Bool) : yes (pure b) = b := rfl

/-- A check that gives an answer and never traps. -/
def Total (m : Blood.M Bool) : Prop := ∃ b, m = .ok b

theorem Total.eq {m : Blood.M Bool} (h : Total m) : m = .ok (yes m) := by
  obtain ⟨b, rfl⟩ := h; rfl

@[simp] theorem pure_ok {α : Type} (a : α) : (pure a : Blood.M α) = .ok a := rfl
@[simp] theorem ok_bind {α β : Type} (a : α) (f : α → Blood.M β) : ((.ok a : Blood.M α) >>= f) = f a := rfl
@[simp] theorem error_bind {α β : Type} (e : Blood.Trap) (f : α → Blood.M β) :
    ((.error e : Blood.M α) >>= f) = .error e := rfl

@[simp] theorem at_first {α : Type} (x : α) (xs : List α) : Blood.at (x :: xs) (Blood.lit 0) = .ok x := rfl
@[simp] theorem at_second {α : Type} (x y : α) (xs : List α) : Blood.at (x :: y :: xs) (Blood.lit 1) = .ok y := rfl

-- ## Loops

theorem forIn_total {α σ : Type} {f : α → σ → Blood.M (ForInStep σ)} (hf : ∀ x st, ∃ r, f x st = .ok r)
    (xs : List α) : ∀ init, ∃ r, forIn xs init f = .ok r := by
  induction xs with
  | nil => intro init; exact ⟨init, rfl⟩
  | cons x xs ih =>
    intro init
    obtain ⟨r, hr⟩ := hf x init
    rw [List.forIn_cons, hr]
    cases r with
    | done b => exact ⟨b, rfl⟩
    | yield b => exact ih b

theorem bind_total {α β : Type} {m : Blood.M α} {f : α → Blood.M β} (hm : ∃ r, m = .ok r)
    (hf : ∀ a, ∃ r, f a = .ok r) : ∃ r, (m >>= f) = .ok r := by
  obtain ⟨a, rfl⟩ := hm; exact hf a

theorem ite_total {β : Type} {b : Bool} {x y : Blood.M β} (hx : ∃ r, x = .ok r) (hy : ∃ r, y = .ok r) :
    ∃ r, (if b = true then x else y) = .ok r := by
  cases b
  · exact hy
  · exact hx

/-- A loop over the places of a list is a loop over the list. -/
theorem forIn_places {α σ : Type} (xs : List α) (body : Nat → σ → Blood.M (ForInStep σ))
    (step : α → σ → Blood.M (ForInStep σ)) :
    ∀ (k : Nat) (_ : ∀ i (h : i < xs.length) st, body (k + i) st = step xs[i] st) (init : σ),
      forIn (List.range' k xs.length) init body = forIn xs init step := by
  induction xs with
  | nil => intro k _ init; rfl
  | cons x xs ih =>
    intro k h init
    have h0 := h 0 (by simp) init
    simp only [Nat.add_zero, List.getElem_cons_zero] at h0
    rw [List.length_cons, List.range'_succ, List.forIn_cons, List.forIn_cons, h0]
    congr 1
    funext r
    cases r with
    | done b => rfl
    | yield b =>
      refine ih (k + 1) (fun i hi st => ?_) b
      have := h (i + 1) (by simpa using hi) st
      simp only [List.getElem_cons_succ] at this
      rw [← this]
      congr 1
      omega

theorem any_eq {α : Type} {f : α → Blood.M Bool} {g : α → Bool} (h : ∀ x, f x = .ok (g x)) (xs : List α) :
    Blood.any xs f = .ok (xs.any g) := by
  induction xs with
  | nil => rfl
  | cons x xs ih =>
    simp only [Blood.any, h, ok_bind, List.any_cons, ih]
    cases g x <;> simp

theorem each_eq {α β : Type} {f : α → Blood.M (Option β)} {g : α → Option β} (h : ∀ x, f x = .ok (g x)) (xs : List α) :
    Blood.each xs f = .ok (xs.filterMap g) := by
  induction xs with
  | nil => rfl
  | cons x xs ih =>
    simp only [Blood.each, h, ok_bind, ih, pure_ok, List.filterMap_cons]
    cases g x <;> simp

-- ## No check of the policy traps

theorem who_matches_total (w : Who) (c : Ctx) : Total (who_matches w c) := by
  cases w <;> simp only [who_matches, Total]
  case CallerAgentOfKind => split <;> exact ⟨_, rfl⟩
  all_goals exact ⟨_, rfl⟩

theorem who_permits_total (w : Who) (c : Ctx) : Total (who_permits w c) := by
  unfold who_permits
  rw [(who_matches_total w c).eq]
  simp only [ok_bind]
  split
  · exact ⟨_, rfl⟩
  · split
    · cases w <;> exact ⟨_, rfl⟩
    · exact ⟨_, rfl⟩

theorem has_name_eq (names : List String) (n : String) : has_name names n = .ok (names.contains n) := by
  unfold has_name
  induction names with
  | nil => rfl
  | cons x xs ih =>
    rw [List.forIn_cons]
    by_cases h : x = n
    · subst h; simp
    · have h' : (x == n) = false := by simp [h]
      have h'' : (n == x) = false := by simp [Ne.symm h]
      simp only [h', Bool.false_eq_true, ite_false, pure_ok, ok_bind, List.contains_cons, h'', Bool.false_or]
      exact ih

theorem fits_total (q : PastQuery) (f : HistoryFact) : Total (q.fits f) := by
  unfold PastQuery.fits
  refine ite_total ?_ ⟨_, rfl⟩
  split <;> exact ⟨_, rfl⟩

theorem newest_total (q : PastQuery) (h : List HistoryFact) : ∃ r, newest q h = .ok r := by
  unfold newest
  refine bind_total (forIn_total (fun x st => bind_total (fits_total q x) fun b => ite_total ⟨_, rfl⟩ ?_) _ _) fun a => ⟨_, rfl⟩
  cases st with
  | none => exact ⟨_, rfl⟩
  | some l => exact ite_total ⟨_, rfl⟩ ⟨_, rfl⟩

theorem caller_id_total (p : Principal) : ∃ r, caller_id p = .ok r := by
  cases p <;> exact ⟨_, rfl⟩

theorem narrowed_total (c : Ctx) (rn id : String) (r : Option String) (sr sc : Bool) (w : Option Blood.I64) :
    ∃ q, narrowed c rn id r sr sc w = .ok q := by
  unfold narrowed
  obtain ⟨who, hw⟩ := caller_id_total c.principal
  rw [hw]
  cases sc <;> cases w <;> exact ⟨_, rfl⟩

theorem eval_total (t : TemporalClause) (h : List HistoryFact) (c : Ctx) (rn id : String) :
    Total (eval_temporal t h c rn id) := by
  induction t with
  | Once r m sr sc w =>
    obtain ⟨q, hq⟩ := narrowed_total c rn id r sr sc w
    unfold eval_temporal
    simp only [asked, hq, ok_bind, pure_ok, at_first]
    exact ⟨_, any_eq (fun x => (fits_total _ x).eq) h⟩
  | Since a b sr sc w =>
    obtain ⟨q, hq⟩ := narrowed_total c rn id none sr sc w
    obtain ⟨q', hq'⟩ := narrowed_total c rn id none sr sc none
    unfold eval_temporal
    simp only [asked, hq, hq', ok_bind, pure_ok, at_first, at_second]
    refine bind_total (newest_total _ _) fun r => ?_
    cases r with
    | none => exact ⟨_, rfl⟩
    | some first =>
      refine bind_total ⟨_, any_eq (g := fun f => yes (PastQuery.fits { q' with move_name := some b, newest := true } f) && Blood.gt f.seq first.seq) (fun f => ?_) h⟩ fun _ => ⟨_, rfl⟩
      rw [(fits_total _ f).eq]; rfl
  | Previous m sr =>
    obtain ⟨q, hq⟩ := narrowed_total c rn id none sr false none
    unfold eval_temporal
    simp only [asked, hq, ok_bind, pure_ok, at_first]
    refine bind_total (newest_total _ _) fun r => ?_
    cases r with
    | none => exact ⟨_, rfl⟩
    | some l => exact ite_total ⟨_, rfl⟩ ⟨_, rfl⟩
  | CountAtLeast r m sc w l =>
    obtain ⟨q, hq⟩ := narrowed_total c rn id r false sc (some w)
    unfold eval_temporal
    simp only [asked, hq, ok_bind, pure_ok, at_first]
    refine bind_total ⟨_, each_eq (g := fun f => if yes (PastQuery.fits { q with move_name := m, top := Blood.toU64 (Blood.max l (Blood.lit 0)) } f) then some f.seq else none) (fun f => ?_) h⟩ fun _ => ⟨_, rfl⟩
    rw [(fits_total _ f).eq]
    simp only [ok_bind, yes_ok]
    split <;> rename_i hy <;> simp [hy]
  | Not a ih => unfold eval_temporal; simp only [asked, ok_bind, pure_ok]; rw [ih.eq]; exact ⟨_, rfl⟩
  | And a b iha ihb =>
    unfold eval_temporal; simp only [asked, ok_bind, pure_ok]; rw [iha.eq, ihb.eq]
    simp only [ok_bind]; split <;> exact ⟨_, rfl⟩
  | Or a b iha ihb =>
    unfold eval_temporal; simp only [asked, ok_bind, pure_ok]; rw [iha.eq, ihb.eq]
    simp only [ok_bind]; split <;> exact ⟨_, rfl⟩

theorem counts_after_total (s : PolicyStmt) (h : List HistoryFact) (c : Ctx) (rn : String) :
    Total (counts_after s h c rn) := by
  unfold counts_after
  cases s.when_temporal with
  | none =>
    cases s.unless_temporal with
    | none => exact ⟨_, rfl⟩
    | some u => exact bind_total (eval_total u h c rn _) fun _ => ite_total ⟨_, rfl⟩ ⟨_, rfl⟩
  | some t =>
    refine bind_total (eval_total t h c rn _) fun _ => ite_total ⟨_, rfl⟩ ?_
    cases s.unless_temporal with
    | none => exact ⟨_, rfl⟩
    | some u => exact bind_total (eval_total u h c rn _) fun _ => ite_total ⟨_, rfl⟩ ⟨_, rfl⟩

-- ## What `decide` comes to

/-- Whether the statement's own condition on the record holds. -/
def meets (holding : List String) (s : PolicyStmt) : Bool :=
  match s.when with
  | .Always => true
  | .WhenHolds name => holding.contains name

/-- Whether what the statement asks about the past lets it count. Where nobody looked, only a `Forbid` does. -/
def pastAllows (ctx : Ctx) (record : String) (past : Option (List HistoryFact)) (s : PolicyStmt) : Bool :=
  !yes s.looks_back ||
    match past with
    | some facts => yes (counts_after s facts ctx record)
    | none => s.decide == .Forbid

/-- Whether the statement is about this request and this caller, and all its conditions hold. -/
def applies (covers : What → Blood.M Bool) (ctx : Ctx) (holding : List String) (record : String)
    (past : Option (List HistoryFact)) (s : PolicyStmt) : Bool :=
  yes (covers s.what) && yes (who_matches s.who ctx) && meets holding s && pastAllows ctx record past s

def refusal : Decision := .Deny "NoMatchingPermit: nothing lets this caller do this."
def forbiddance : Decision := .Deny "ExplicitForbid: this caller is kept from doing this."

/-- The rule as the policy's authors say it: a `Forbid` that applies wins, then a `Permit` that applies, and with
neither the answer is no. -/
def verdict (applies : PolicyStmt → Bool) (ctx : Ctx) (statements : List PolicyStmt) : Decision :=
  if statements.any fun s => applies s && s.decide == .Forbid then forbiddance
  else if statements.any fun s => applies s && s.decide == .Permit && yes (who_permits s.who ctx) then .Allow
  else refusal

/-- One statement's turn in the loop, with whether an earlier one permitted. -/
def turn (applies : PolicyStmt → Bool) (ctx : Ctx) (s : PolicyStmt) (st : Option Decision × Bool) :
    Blood.M (ForInStep (Option Decision × Bool)) :=
  if applies s then
    match s.decide with
    | .Forbid => .ok (.done (some forbiddance, st.2))
    | .Permit => .ok (.yield (none, st.2 || yes (who_permits s.who ctx)))
  else .ok (.yield (none, st.2))

theorem turns (ap : PolicyStmt → Bool) (ctx : Ctx) (ss : List PolicyStmt) : ∀ p,
    ∃ q, forIn ss (none, p) (turn ap ctx) = .ok q ∧
      (match q with | (some d, _) => d | (none, b) => if b then .Allow else refusal) =
        if ss.any (fun s => ap s && s.decide == .Forbid) then forbiddance
        else if p || ss.any (fun s => ap s && s.decide == .Permit && yes (who_permits s.who ctx)) then .Allow
        else refusal := by
  induction ss with
  | nil => intro p; exact ⟨_, rfl, by simp⟩
  | cons s ss ih =>
    intro p
    rw [List.forIn_cons]
    cases ha : ap s with
    | false =>
      have ht : turn ap ctx s (none, p) = .ok (.yield (none, p)) := by simp [turn, ha]
      obtain ⟨q, hq, hv⟩ := ih p
      exact ⟨q, by rw [ht]; exact hq, by simp [hv, ha]⟩
    | true =>
      cases hd : s.decide with
      | Forbid =>
        have ht : turn ap ctx s (none, p) = .ok (.done (some forbiddance, p)) := by simp [turn, ha, hd]
        exact ⟨_, by rw [ht]; rfl, by simp [ha, hd]⟩
      | Permit =>
        have ht : turn ap ctx s (none, p) = .ok (.yield (none, p || yes (who_permits s.who ctx))) := by
          simp [turn, ha, hd]
        obtain ⟨q, hq, hv⟩ := ih (p || yes (who_permits s.who ctx))
        exact ⟨q, by rw [ht]; exact hq, by simp [hv, ha, hd, Bool.or_assoc]⟩

/-- For any app, caller, past and statements put on while it runs, `decide` gives the verdict, and never traps. The
two bounds are that the statements can be counted in 64 bits, and that `covers` answers. -/
theorem decide_is_verdict (app : AppIr) (ctx : Ctx) (holding : List String) (covers : What → Blood.M Bool)
    (record : String) (live : List PolicyStmt) (past : Option (List HistoryFact))
    (hc : ∀ w, Total (covers w)) (hn : app.statements.length + live.length < 18446744073709551616) :
    temper_policy.decide app ctx holding covers record live past =
      .ok (verdict (applies covers ctx holding record past) ctx (app.statements ++ live)) := by
  obtain ⟨q, hq, hv⟩ := turns (applies covers ctx holding record past) ctx (app.statements ++ live) false
  unfold temper_policy.decide
  have hadd : Blood.add (Blood.len app.statements) (Blood.len live) = .ok (app.statements ++ live).length := by
    show Blood.u64 _ = _
    simp only [Blood.u64, Blood.len, List.length_append]
    rw [ite_eq_left hn]
  rw [hadd]
  simp only [ok_bind]
  have hr : Blood.range (Blood.lit 0) (app.statements ++ live).length = List.range' 0 (app.statements ++ live).length := rfl
  rw [hr, forIn_places (app.statements ++ live) _ (turn (applies covers ctx holding record past) ctx) 0 ?_, hq]
  · obtain ⟨d, b⟩ := q
    simp only [Bool.false_or] at hv
    rw [verdict, ← hv]
    cases d with
    | some d => rfl
    | none => cases b <;> rfl
  intro i hi st
  -- The statement at `i` is one of the app's own, or one put on while it runs.
  have pick : ∀ (rest : PolicyStmt → Blood.M (ForInStep (Option Decision × Bool))),
      (if Blood.lt (0 + i) (Blood.len app.statements) = true then Blood.at app.statements (0 + i) >>= rest
        else Blood.sub (0 + i) (Blood.len app.statements) >>= fun k => Blood.at live k >>= rest) =
      rest (app.statements ++ live)[i] := by
    intro rest
    simp only [Nat.zero_add, Blood.lt, Blood.len, decide_eq_true_eq]
    by_cases h : i < app.statements.length
    · simp [h, Blood.at, List.getElem_append_left h]
    · have h' : app.statements.length ≤ i := Nat.le_of_not_lt h
      have hl : i - app.statements.length < live.length := by simp at hi; omega
      simp [h, h', Blood.sub, Blood.at, List.getElem_append_right h', hl]
  refine (pick _).trans ?_
  generalize (app.statements ++ live)[i] = s
  obtain ⟨b1, h1⟩ := hc s.what
  obtain ⟨b2, h2⟩ := who_matches_total s.who ctx
  obtain ⟨b3, h3⟩ := who_permits_total s.who ctx
  obtain ⟨b4, h4⟩ : Total s.looks_back := ⟨_, rfl⟩
  rcases past with _ | facts
  · cases b1 <;> cases b2 <;> cases hw : s.when <;> cases b4 <;> cases hd : s.decide <;> cases b3 <;>
      simp [turn, applies, meets, pastAllows, h1, h2, h3, h4, hw, hd, has_name_eq, forbidden, forbiddance] <;>
      split <;> simp_all
  · obtain ⟨b5, h5⟩ := counts_after_total s facts ctx record
    cases b1 <;> cases b2 <;> cases hw : s.when <;> cases b4 <;> cases hd : s.decide <;> cases b3 <;> cases b5 <;>
      simp [turn, applies, meets, pastAllows, h1, h2, h3, h4, h5, hw, hd, has_name_eq, forbidden, forbiddance] <;>
      split <;> simp_all

/-- `decide` says yes exactly if no `Forbid` that applies is there and a `Permit` that applies is, for this caller. -/
theorem allow_iff (app : AppIr) (ctx : Ctx) (holding : List String) (covers : What → Blood.M Bool)
    (record : String) (live : List PolicyStmt) (past : Option (List HistoryFact)) (hc : ∀ w, Total (covers w)) :
    temper_policy.decide app ctx holding covers record live past = .ok .Allow ↔
      app.statements.length + live.length < 18446744073709551616 ∧
      (∀ s ∈ app.statements ++ live, applies covers ctx holding record past s = true → s.decide ≠ .Forbid) ∧
      (∃ s ∈ app.statements ++ live, applies covers ctx holding record past s = true ∧ s.decide = .Permit ∧
        who_permits s.who ctx = .ok true) := by
  by_cases hn : app.statements.length + live.length < 18446744073709551616
  · rw [decide_is_verdict app ctx holding covers record live past hc hn]
    have hp : ∀ s : PolicyStmt, yes (who_permits s.who ctx) = true ↔ who_permits s.who ctx = .ok true := by
      intro s; rw [(who_permits_total s.who ctx).eq]; simp
    simp only [verdict, hn, true_and]
    constructor
    · intro h
      split at h
      · simp [forbiddance] at h
      · rename_i hf
        split at h
        · rename_i hy
          simp only [List.any_eq_true, Bool.and_eq_true, beq_iff_eq, not_exists, not_and] at hf hy
          obtain ⟨s, hs, ⟨ha, hd⟩, hw⟩ := hy
          exact ⟨fun s hs ha => hf s hs ha, s, hs, ha, hd, (hp s).1 hw⟩
        · simp [refusal] at h
    · rintro ⟨hf, s, hs, ha, hd, hw⟩
      rw [ite_eq_right, ite_eq_left]
      · simp only [List.any_eq_true, Bool.and_eq_true, beq_iff_eq]
        exact ⟨s, hs, ⟨ha, hd⟩, (hp s).2 hw⟩
      · simp only [List.any_eq_true, Bool.and_eq_true, beq_iff_eq, not_exists, not_and]
        exact fun s hs ha => hf s hs ha
  · constructor
    · intro h
      unfold temper_policy.decide at h
      have hadd : Blood.add (Blood.len app.statements) (Blood.len live) = .error .integerOverflow := by
        show Blood.u64 _ = _
        simp only [Blood.u64, Blood.len]
        rw [ite_eq_right hn]
      rw [hadd] at h
      simp at h
    · intro h; exact absurd h.1 hn

-- ## The move of a record

/-- Whether a statement is about this move, by this caller, now. -/
def onMove (ctx : Ctx) (holding : List String) (record move : String) (past : Option (List HistoryFact)) :
    PolicyStmt → Bool :=
  applies (fun what => is_move what record move) ctx holding record past

theorem is_move_total (what : What) (record move : String) : Total (is_move what record move) := by
  cases what <;> exact ⟨_, rfl⟩

theorem move_allow_iff (app : AppIr) (live : List PolicyStmt) (record move : String) (ctx : Ctx)
    (holding : List String) (past : List HistoryFact) :
    decide_move_with_history app live record move ctx holding past = .ok .Allow ↔
      app.statements.length + live.length < 18446744073709551616 ∧
      (∀ s ∈ app.statements ++ live, onMove ctx holding record move (some past) s = true → s.decide ≠ .Forbid) ∧
      (∃ s ∈ app.statements ++ live, onMove ctx holding record move (some past) s = true ∧ s.decide = .Permit ∧
        who_permits s.who ctx = .ok true) :=
  allow_iff app ctx holding (fun what => is_move what record move) record live (some past)
    (fun what => is_move_total what record move)

/-- **Default deny.** With no `Permit` that applies, the answer is one of the two noes. -/
theorem default_deny (app : AppIr) (live : List PolicyStmt) (record move : String) (ctx : Ctx)
    (holding : List String) (past : List HistoryFact)
    (hn : app.statements.length + live.length < 18446744073709551616)
    (none_permits : ∀ s ∈ app.statements ++ live, s.decide = .Permit →
      onMove ctx holding record move (some past) s = false) :
    decide_move_with_history app live record move ctx holding past = .ok refusal ∨
    decide_move_with_history app live record move ctx holding past = .ok forbiddance := by
  have hv : decide_move_with_history app live record move ctx holding past =
      .ok (verdict (onMove ctx holding record move (some past)) ctx (app.statements ++ live)) :=
    decide_is_verdict app ctx holding (fun what => is_move what record move) record live (some past)
      (fun what => is_move_total what record move) hn
  rw [hv]
  unfold verdict
  split
  · exact .inr rfl
  · rw [ite_eq_right]
    · exact .inl rfl
    · simp only [List.any_eq_true, Bool.and_eq_true, beq_iff_eq, not_exists, not_and]
      intro s hs ⟨ha, hd⟩
      rw [none_permits s hs hd] at ha
      exact absurd ha (by simp)

/-- An app that says nothing lets nobody do anything. -/
theorem silence_denies (app : AppIr) (record move : String) (ctx : Ctx) (holding : List String)
    (past : List HistoryFact) (h : app.statements = []) :
    decide_move_with_history app [] record move ctx holding past = .ok refusal := by
  have hv := decide_is_verdict app ctx holding (fun what => is_move what record move) record [] (some past)
      (fun what => is_move_total what record move) (by simp [h])
  exact hv.trans (by simp [verdict, h])

/-- **Forbid overrides permit.** One `Forbid` that applies decides, whatever else the policy holds. -/
theorem forbid_overrides_permit (app : AppIr) (live : List PolicyStmt) (record move : String) (ctx : Ctx)
    (holding : List String) (past : List HistoryFact)
    (hn : app.statements.length + live.length < 18446744073709551616)
    (s : PolicyStmt) (hs : s ∈ app.statements ++ live) (hd : s.decide = .Forbid)
    (ha : onMove ctx holding record move (some past) s = true) :
    decide_move_with_history app live record move ctx holding past = .ok forbiddance := by
  have hv := decide_is_verdict app ctx holding (fun what => is_move what record move) record live (some past)
      (fun what => is_move_total what record move) hn
  refine hv.trans ?_
  unfold verdict
  rw [ite_eq_left]
  simp only [List.any_eq_true, Bool.and_eq_true, beq_iff_eq]
  exact ⟨s, hs, ha, hd⟩

-- ## What was done before

/-- **An unmet prerequisite denies.** If each `Permit` on the move asks for something of the past that did not
happen, the move is refused. -/
theorem unmet_prerequisite_denies (app : AppIr) (live : List PolicyStmt) (record move : String) (ctx : Ctx)
    (holding : List String) (past : List HistoryFact)
    (unmet : ∀ s ∈ app.statements ++ live, s.decide = .Permit → is_move s.what record move = .ok true →
      ∃ t, s.when_temporal = some t ∧ eval_temporal t past ctx record ctx.own_id = .ok false) :
    decide_move_with_history app live record move ctx holding past ≠ .ok .Allow := by
  intro h
  obtain ⟨_, _, s, hs, ha, hd, _⟩ := (move_allow_iff ..).1 h
  simp only [onMove, applies, Bool.and_eq_true] at ha
  obtain ⟨⟨⟨hc, _⟩, _⟩, hp⟩ := ha
  have hc' : is_move s.what record move = .ok true := by rw [(is_move_total s.what record move).eq, hc]
  obtain ⟨t, ht, hf⟩ := unmet s hs hd hc'
  simp [pastAllows, PolicyStmt.looks_back, counts_after, ht, hf] at hp

/-- `Once` a move was made is false of a past in which no such move was. -/
theorem once_is_false (r : Option String) (m : String) (sr sc : Bool) (w : Option Blood.I64) (past : List HistoryFact)
    (ctx : Ctx) (record id : String) (never : ∀ f ∈ past, f.move_name ≠ m) :
    eval_temporal (.Once r m sr sc w) past ctx record id = .ok false := by
  obtain ⟨q, hq⟩ := narrowed_total ctx record id r sr sc w
  unfold eval_temporal
  simp only [asked, hq, ok_bind, pure_ok, at_first]
  rw [any_eq (fun x => (fits_total _ x).eq) past]
  congr 1
  rw [List.any_eq_false]
  intro f hf
  unfold PastQuery.fits
  simp [Ne.symm (never f hf)]

/-- So where every `Permit` on a move asks that `first` was made, nobody makes the move before `first`. -/
theorem nothing_before_its_prerequisite (app : AppIr) (live : List PolicyStmt) (record move first : String)
    (ctx : Ctx) (holding : List String) (past : List HistoryFact)
    (asks : ∀ s ∈ app.statements ++ live, s.decide = .Permit → is_move s.what record move = .ok true →
      ∃ r sr sc w, s.when_temporal = some (.Once r first sr sc w))
    (never : ∀ f ∈ past, f.move_name ≠ first) :
    decide_move_with_history app live record move ctx holding past ≠ .ok .Allow := by
  refine unmet_prerequisite_denies app live record move ctx holding past fun s hs hd hc => ?_
  obtain ⟨r, sr, sc, w, ht⟩ := asks s hs hd hc
  exact ⟨_, ht, once_is_false r first sr sc w past ctx record ctx.own_id never⟩

/-- Where nobody looked at the past, a `Permit` that asks about it permits nothing. -/
theorem past_not_looked_up_denies (app : AppIr) (record move : String) (ctx : Ctx) (holding : List String)
    (asks : ∀ s ∈ app.statements, s.decide = .Permit → is_move s.what record move = .ok true →
      s.looks_back = .ok true) :
    decide_move app record move ctx holding ≠ .ok .Allow := by
  intro h
  obtain ⟨_, _, s, hs, ha, hd, _⟩ := (allow_iff app ctx holding (fun what => is_move what record move) "" [] none
    (fun what => is_move_total what record move)).1 h
  simp only [applies, Bool.and_eq_true] at ha
  obtain ⟨⟨⟨hc, _⟩, _⟩, hp⟩ := ha
  have hc' : is_move s.what record move = .ok true := by rw [(is_move_total s.what record move).eq, hc]
  simp [pastAllows, asks s (by simpa using hs) hd hc', hd] at hp

-- ## No privilege escalation

/-- **Every yes has a grant behind it**: a `Permit` in the policy that names this record and this move, and names
this caller. -/
theorem allow_has_a_grant (app : AppIr) (live : List PolicyStmt) (record move : String) (ctx : Ctx)
    (holding : List String) (past : List HistoryFact)
    (h : decide_move_with_history app live record move ctx holding past = .ok .Allow) :
    ∃ s ∈ app.statements ++ live, s.decide = .Permit ∧
      (∃ moves, s.what = .MovesOf record moves ∧ move ∈ moves) ∧
      who_matches s.who ctx = .ok true ∧ who_permits s.who ctx = .ok true := by
  obtain ⟨_, _, s, hs, ha, hd, hw⟩ := (move_allow_iff ..).1 h
  simp only [onMove, applies, Bool.and_eq_true] at ha
  obtain ⟨⟨⟨hc, hm⟩, _⟩, _⟩ := ha
  refine ⟨s, hs, hd, ?_, by rw [(who_matches_total s.who ctx).eq, hm], hw⟩
  cases hwh : s.what <;> simp [hwh, is_move, Blood.contains] at hc
  case MovesOf r ms => exact ⟨ms, by rw [hc.1], hc.2⟩

/-- **An agent hired for some roles acts in no other.** What it may do is permitted to a role that it was hired for
and that it holds, or to agents of its kind. -/
theorem hired_agent_keeps_to_its_roles (app : AppIr) (live : List PolicyStmt) (record move : String) (ctx : Ctx)
    (holding : List String) (past : List HistoryFact) (hired : List String) (hh : ctx.only_roles = some hired)
    (h : decide_move_with_history app live record move ctx holding past = .ok .Allow) :
    ∃ s ∈ app.statements ++ live, s.decide = .Permit ∧
      ((∃ role, s.who = .HasRole role ∧ role ∈ hired ∧ role ∈ ctx.roles) ∨
       (∃ kind actor person, s.who = .CallerAgentOfKind kind ∧ ctx.principal = .Agent actor person kind)) := by
  obtain ⟨s, hs, hd, _, hm, hw⟩ := allow_has_a_grant app live record move ctx holding past h
  refine ⟨s, hs, hd, ?_⟩
  unfold who_permits at hw
  rw [hm] at hw
  cases hwho : s.who <;> simp [hwho, hh, Blood.contains, who_matches] at hw hm
  case HasRole role => exact .inl ⟨role, rfl, hw, hm⟩
  case CallerAgentOfKind kind =>
    split at hm
    · rename_i a p k hp
      simp at hm
      exact .inr ⟨kind, a, p, rfl, by rw [hp, hm]⟩
    · simp at hm

theorem eval_ignores_hiring (t : TemporalClause) (h : List HistoryFact) (c : Ctx) (roles : Option (List String))
    (rn id : String) : eval_temporal t h { c with only_roles := roles } rn id = eval_temporal t h c rn id := by
  have ha : ∀ t, asked t { c with only_roles := roles } rn id = asked t c rn id := by
    intro t; cases t <;> rfl
  induction t with
  | Not a ih => unfold eval_temporal; rw [ha]; simp only [ih]
  | And a b iha ihb => unfold eval_temporal; rw [ha]; simp only [iha, ihb]
  | Or a b iha ihb => unfold eval_temporal; rw [ha]; simp only [iha, ihb]
  | _ => unfold eval_temporal; rw [ha]

/-- **To be hired for some roles only takes away.** What such an agent may do, it may do unrestricted. -/
theorem hiring_adds_nothing (app : AppIr) (live : List PolicyStmt) (record move : String) (ctx : Ctx)
    (holding : List String) (past : List HistoryFact) (hired : List String)
    (h : decide_move_with_history app live record move { ctx with only_roles := some hired } holding past = .ok .Allow) :
    decide_move_with_history app live record move { ctx with only_roles := none } holding past = .ok .Allow := by
  have same : ∀ s, onMove { ctx with only_roles := some hired } holding record move (some past) s =
      onMove { ctx with only_roles := none } holding record move (some past) s := by
    intro s
    have hm : who_matches s.who { ctx with only_roles := some hired } = who_matches s.who { ctx with only_roles := none } := by
      cases s.who <;> rfl
    have hp : counts_after s past { ctx with only_roles := some hired } record =
        counts_after s past { ctx with only_roles := none } record := by
      unfold counts_after
      simp only [eval_ignores_hiring]
    simp only [onMove, applies, pastAllows, hm, hp]
  obtain ⟨hn, hf, s, hs, ha, hd, hw⟩ := (move_allow_iff ..).1 h
  refine (move_allow_iff ..).2 ⟨hn, fun s hs ha => hf s hs (by rw [same]; exact ha), s, hs, by rw [← same]; exact ha, hd, ?_⟩
  unfold who_permits at hw ⊢
  have hm : who_matches s.who { ctx with only_roles := some hired } = who_matches s.who { ctx with only_roles := none } := by
    cases s.who <;> rfl
  rw [hm] at hw
  obtain ⟨b, hb⟩ := who_matches_total s.who { ctx with only_roles := none }
  rw [hb] at hw ⊢
  cases b
  · simp at hw
  · rfl

/-- **A `Forbid` put on while the app runs opens nothing.** What is allowed with it was allowed without it. -/
theorem forbids_open_nothing (app : AppIr) (live extra : List PolicyStmt) (record move : String) (ctx : Ctx)
    (holding : List String) (past : List HistoryFact) (only_forbids : ∀ s ∈ extra, s.decide = .Forbid)
    (h : decide_move_with_history app (live ++ extra) record move ctx holding past = .ok .Allow) :
    decide_move_with_history app live record move ctx holding past = .ok .Allow := by
  obtain ⟨hn, hf, s, hs, ha, hd, hw⟩ := (move_allow_iff ..).1 h
  refine (move_allow_iff ..).2 ⟨by simp at hn; omega, fun s hs ha => hf s ?_ ha, s, ?_, ha, hd, hw⟩
  · simp only [List.mem_append] at hs ⊢; exact hs.elim .inl fun h => .inr (.inl h)
  · simp only [List.mem_append] at hs ⊢
    rcases hs with hs | hs | hs
    · exact .inl hs
    · exact .inr hs
    · exact absurd (only_forbids s hs) (by simp [hd])

/-- An agent hired for some roles never changes the app itself, its policy included. -/
theorem hired_agent_changes_no_app (app : AppIr) (live : List PolicyStmt) (change : AppChangeKind) (ctx : Ctx)
    (past : List HistoryFact) (hired : List String) (hh : ctx.only_roles = some hired) :
    decide_app_change app change ctx = .ok refusal ∧
    decide_app_change_with_history app live change ctx past = .ok refusal := by
  constructor
  · unfold decide_app_change; simp [hh, no_permit, refusal]
  · unfold decide_app_change_with_history; simp [hh, no_permit, refusal]

/-- An agent never lifts a rule that is about itself. -/
theorem agent_lifts_no_rule_on_itself (rule : PolicyStmt) (ctx : Ctx) (actor person kind : String)
    (hp : ctx.principal = .Agent actor person kind) (hm : who_matches rule.who ctx = .ok true) :
    may_lift rule ctx = .ok false := by
  unfold may_lift; simp [hp, hm]

/-- Of two decisions put together, a `Forbid` in either wins, and a yes comes from one of them. -/
theorem or_adds_nothing (a b : Decision) (h : a.or b = .ok .Allow) :
    (a = .Allow ∨ b = .Allow) ∧ a ≠ forbiddance ∧ b ≠ forbiddance := by
  have hf : forbidden = .ok forbiddance := rfl
  unfold Decision.or at h
  rw [hf] at h
  simp only [ok_bind, pure_ok] at h
  by_cases ha : a = forbiddance
  · simp [ha, forbiddance] at h
  by_cases hb : b = forbiddance
  · simp [hb, forbiddance] at h
  refine ⟨?_, ha, hb⟩
  simp [ha, hb, Decision.is_allowed] at h
  cases a <;> simp_all

-- ## Reading a field

/-- **Every field that is shown has a grant behind it**: a `Permit` that names the record type, and names the field or
all of them, and names this caller. -/
theorem read_has_a_grant (app : AppIr) (record field : String) (ctx : Ctx) (holding : List String)
    (h : decide_read_field app record field ctx holding = .ok .Allow) :
    ∃ s ∈ app.statements, s.decide = .Permit ∧
      (∃ all fields, s.what = .ReadsOf record all fields ∧ (all = true ∨ field ∈ fields)) ∧
      who_matches s.who ctx = .ok true ∧ who_permits s.who ctx = .ok true := by
  have hno : no_permit = .ok refusal := rfl
  unfold decide_read_field at h
  rw [hno] at h
  cases hr : app.find_record record with
  | error e => rw [hr] at h; simp at h
  | ok found =>
    rw [hr] at h
    cases found with
    | none => simp [refusal] at h
    | some r =>
      simp only [ok_bind, pure_ok] at h
      cases hf : has_field r field with
      | error e => rw [hf] at h; simp at h
      | ok b =>
        rw [hf] at h
        cases b with
        | false => simp [refusal] at h
        | true =>
          simp only [ok_bind, Bool.not_true, Bool.false_eq_true, ite_false] at h
          obtain ⟨_, _, s, hs, ha, hd, hw⟩ := (allow_iff app ctx holding _ "" [] none (by
            intro w; cases w <;> exact ⟨_, rfl⟩)).1 h
          simp only [applies, Bool.and_eq_true] at ha
          obtain ⟨⟨⟨hc, hm⟩, _⟩, _⟩ := ha
          refine ⟨s, by simpa using hs, hd, ?_, by rw [(who_matches_total s.who ctx).eq, hm], hw⟩
          cases hwh : s.what <;> simp [hwh, Blood.contains] at hc
          case ReadsOf r all fs => exact ⟨all, fs, by rw [hc.1], hc.2⟩

-- ## These are not empty words

/-- An app where the owner may ship an order once somebody approved it, and an agent never may. -/
def shop (pool : ExprPool) : AppIr :=
  { name := "shop", summary := "", version := 1, records := [], roles := ["owner"], groups := [], agent_kinds := [],
    imports := [], modules := [], doors := [], rules := [], exprs := pool,
    statements := [
      { decide := .Permit, who := .HasRole "owner", what := .MovesOf "Order" ["ship"], when := .Always,
        when_temporal := some (.Once none "approve" false false none) },
      { decide := .Forbid, who := .CallerAgent, what := .MovesOf "Order" ["ship"], when := .Always }] }

def ada : Ctx := { principal := .Person "ada", roles := ["owner"], groups := [], now_ms := 9, cause := .ByRequest, own_id := "o1" }
def bot : Ctx := { ada with principal := .Agent "bot" "ada" "helper" }
/-- An agent with its person's role, which was hired for another. -/
def hiredForLess : Ctx := { bot with only_roles := some ["packer"] }
def approval : HistoryFact := { seq := 1, record := "Order", record_id := "o1", move_name := "approve", caller_id := "person:kim", at_ms := 5 }

example (pool : ExprPool) : decide_move_with_history (shop pool) [] "Order" "ship" ada [] [approval] = .ok .Allow := by rfl
example (pool : ExprPool) : decide_move_with_history (shop pool) [] "Order" "ship" ada [] [] = .ok refusal := by rfl
example (pool : ExprPool) : decide_move_with_history (shop pool) [] "Order" "ship" bot [] [approval] = .ok forbiddance := by rfl
example (pool : ExprPool) : decide_move { shop pool with statements := [{ decide := .Permit, who := .HasRole "owner", what := .MovesOf "Order" ["ship"], when := .Always }] } "Order" "ship" hiredForLess [] = .ok refusal := by rfl

end PolicyProofs
