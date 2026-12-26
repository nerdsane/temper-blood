-- Written by tools/blood-to-lean from the Blood source. Change that, not this.
import Blood

set_option linter.unusedVariables false
set_option autoImplicit false

-- pkg/policy/eval.blood:6
inductive temper_policy.Decision where
  | Allow
  | Deny (reason : String)
deriving DecidableEq

-- pkg/ir/value.blood:56
opaque temper_ir.FieldType : Type

-- pkg/ir/value.blood:134
structure temper_ir.FieldDecl where
  name : String
  ty : temper_ir.FieldType

-- pkg/ir/value.blood:143
opaque temper_ir.Row : Type

-- pkg/ir/ir.blood:94
opaque temper_ir.MoveIr : Type

-- pkg/ir/ir.blood:111
opaque temper_ir.PredicateIr : Type

-- pkg/ir/ir.blood:118
opaque temper_ir.RuleIr : Type

-- pkg/ir/ir.blood:127
opaque temper_ir.MarkIr : Type

-- pkg/ir/ir.blood:136
opaque temper_ir.TimerDecl : Type

-- pkg/ir/ir.blood:151
opaque temper_ir.StatusTimer : Type

-- pkg/ir/ir.blood:157
structure temper_ir.RecordIr where
  module_name : String
  name : String
  status_field : String
  statuses : (List String)
  fields : (List temper_ir.FieldDecl)
  initial_row : (Option temper_ir.Row)
  moves : (List temper_ir.MoveIr)
  predicates : (List temper_ir.PredicateIr)
  rules : (List temper_ir.RuleIr)
  marks : (List temper_ir.MarkIr)
  timers : (List temper_ir.TimerDecl)
  status_timers : (List temper_ir.StatusTimer)

-- pkg/ir/ir.blood:301
opaque temper_ir.ImportDecl : Type

-- pkg/ir/ir.blood:281
opaque temper_ir.ModuleDecl : Type

-- pkg/ir/ir.blood:222
opaque temper_ir.DoorDecl : Type

-- pkg/ir/ir.blood:306
inductive temper_ir.Decide where
  | Permit
  | Forbid
deriving DecidableEq

-- pkg/ir/ir.blood:309
inductive temper_ir.Who where
  | HasRole (a0 : String)
  | InGroup (a0 : String)
  | CallerPerson
  | CallerAgent
  | CallerAgentOfKind (a0 : String)
  | CallerApp
  | CallerPlatform
  | CallerHook
  | CallerAnonymous
deriving DecidableEq

-- pkg/ir/ir.blood:323
inductive temper_ir.AppChangeKind where
  | AppPropose
  | AppDeploy
  | AppGiveGrant
  | AppTakeGrant
  | AppReadProposals
  | AppSetApprover
  | AppSetEnvelope
  | AppSetStandingPolicy
  | AppHold
  | AppRename
  | AppDelete
  | AppWriteVaultKey
deriving DecidableEq

-- pkg/ir/ir.blood:340
inductive temper_ir.AppPart where
  | AppGrants
  | AppEventStream
  | AppPendingWork
  | AppVaultKeys
  | AppStatus
  | AppCommits
deriving DecidableEq

-- pkg/ir/ir.blood:344
inductive temper_ir.What where
  | MovesOf (record : String) (moves : (List String))
  | ReadsOf (record : String) (all_fields : Bool) (fields : (List String))
  | ChangesOfApp (a0 : temper_ir.AppChangeKind)
  | ReadsOfApp (a0 : temper_ir.AppPart)
deriving DecidableEq

-- pkg/ir/ir.blood:353
inductive temper_ir.When where
  | Always
  | WhenHolds (a0 : String)
deriving DecidableEq

-- pkg/ir/ir.blood:361
inductive temper_ir.TemporalClause where
  | Once (record : (Option String) := none) (move_name : String) (same_record : Bool := false) (same_caller : Bool := false) (within_ms : (Option Blood.I64) := none)
  | Since (trigger_move : String) (reset_move : String) (same_record : Bool := false) (same_caller : Bool := false) (within_ms : (Option Blood.I64) := none)
  | Previous (move_name : String) (same_record : Bool := false)
  | CountAtLeast (record : (Option String) := none) (move_name : (Option String) := none) (same_caller : Bool := false) (within_ms : Blood.I64) (limit : Blood.I64)
  | Not (a0 : temper_ir.TemporalClause)
  | And (a0 : temper_ir.TemporalClause) (a1 : temper_ir.TemporalClause)
  | Or (a0 : temper_ir.TemporalClause) (a1 : temper_ir.TemporalClause)
deriving DecidableEq

-- pkg/ir/ir.blood:381
structure temper_ir.PolicyStmt where
  decide : temper_ir.Decide
  who : temper_ir.Who
  what : temper_ir.What
  when : temper_ir.When
  when_temporal : (Option temper_ir.TemporalClause) := none
  unless_temporal : (Option temper_ir.TemporalClause) := none
deriving DecidableEq

-- pkg/ir/expr.blood:119
opaque temper_ir.ExprPool : Type

-- pkg/ir/ir.blood:397
structure temper_ir.AppIr where
  name : String
  summary : String
  version : Blood.U64
  records : (List temper_ir.RecordIr)
  roles : (List String)
  groups : (List String)
  agent_kinds : (List String)
  imports : (List temper_ir.ImportDecl)
  modules : (List temper_ir.ModuleDecl)
  doors : (List temper_ir.DoorDecl)
  statements : (List temper_ir.PolicyStmt)
  rules : (List temper_ir.RuleIr)
  exprs : temper_ir.ExprPool

-- pkg/ir/value.blood:181
inductive temper_ir.Principal where
  | Person (a0 : String)
  | Agent (actor : String) (acting_for : String) (kind : String)
  | App (a0 : String)
  | Platform
  | Hook (a0 : String)
  | Anonymous
deriving DecidableEq

-- pkg/ir/value.blood:201
inductive temper_ir.Cause where
  | ByRequest
  | ByTimer
  | ByIntent
  | ByMessage
  | ByEffectAnswer
deriving DecidableEq

-- pkg/ir/value.blood:206
structure temper_ir.Ctx where
  principal : temper_ir.Principal
  roles : (List String)
  groups : (List String)
  only_roles : (Option (List String)) := none
  now_ms : Blood.I64
  cause : temper_ir.Cause
  own_id : String
  sender : String := ""
  mint : String := ""
deriving DecidableEq

-- pkg/policy/temporal.blood:11
structure temper_policy.HistoryFact where
  seq : Blood.U64
  record : String
  record_id : String
  move_name : String
  caller_id : String
  at_ms : Blood.I64
deriving DecidableEq

-- pkg/policy/eval.blood:21
def temper_policy.who_matches (who : temper_ir.Who) (ctx : temper_ir.Ctx) : Blood.M Bool := do
  match who with
  | (.HasRole role) =>
      pure (Blood.contains ctx.roles role)
  | (.InGroup group) =>
      pure (Blood.contains ctx.groups group)
  | .CallerPerson =>
      pure (ctx.principal matches (.Person _))
  | .CallerAgent =>
      pure (ctx.principal matches (.Agent ..))
  | (.CallerAgentOfKind wanted) =>
      match ctx.principal with
      | (.Agent (kind := kind) ..) =>
          pure (kind == wanted)
      | _ =>
          pure false
  | .CallerApp =>
      pure (ctx.principal matches (.App _))
  | .CallerPlatform =>
      pure (ctx.principal matches .Platform)
  | .CallerHook =>
      pure (ctx.principal matches (.Hook _))
  | .CallerAnonymous =>
      pure (ctx.principal matches .Anonymous)

-- pkg/policy/eval.blood:75
def temper_policy.has_name (names : (List String)) (name : String) : Blood.M Bool := do
  for n in names do
    if (n == name) then
      return true
  pure false

-- pkg/ir/ir.blood:391
def temper_ir.PolicyStmt.looks_back (s : temper_ir.PolicyStmt) : Blood.M Bool := do
  pure ((Option.isSome s.when_temporal) || (Option.isSome s.unless_temporal))

-- pkg/policy/temporal.blood:16
structure temper_policy.PastQuery where
  record : (Option String) := none
  record_id : (Option String) := none
  move_name : (Option String) := none
  caller_id : (Option String) := none
  since_ms : (Option Blood.I64) := none
  newest : Bool := false
  top : Blood.U64 := (Blood.lit 1)
deriving DecidableEq

-- pkg/policy/temporal.blood:37
def temper_policy.caller_id (p : temper_ir.Principal) : Blood.M String := do
  match p with
  | (.Person name) =>
      pure ("person:" ++ (Blood.text name))
  | (.Agent (actor := actor) (acting_for := acting_for) (kind := kind)) =>
      pure ("agent:" ++ (Blood.text actor) ++ " kind:" ++ (Blood.text kind) ++ " for:" ++ (Blood.text acting_for))
  | (.App name) =>
      pure ("app:" ++ (Blood.text name))
  | .Platform =>
      pure "platform"
  | (.Hook name) =>
      pure ("hook:" ++ (Blood.text name))
  | .Anonymous =>
      pure "anonymous"

-- pkg/policy/temporal.blood:49
def temper_policy.narrowed (ctx : temper_ir.Ctx) (record_name : String) (record_id : String) (record : (Option String)) (same_record : Bool) (same_caller : Bool) (within_ms : (Option Blood.I64)) : Blood.M temper_policy.PastQuery := do
  pure ({ record := (if same_record then (some record_name) else record), record_id := (if same_record then (some record_id) else none), caller_id := (← (do
      if same_caller then
        pure (some (← (temper_policy.caller_id ctx.principal)))
      else
        pure none)), since_ms := (← (do
      match within_ms with
      | (some ms) =>
          pure (some (Blood.saturatingSub ctx.now_ms ms))
      | _ =>
          pure none)) } : temper_policy.PastQuery)

-- pkg/policy/temporal.blood:59
def temper_policy.asked (clause : temper_ir.TemporalClause) (ctx : temper_ir.Ctx) (record_name : String) (record_id : String) : Blood.M (List temper_policy.PastQuery) := do
  match clause with
  | (.Once (record := record) (move_name := move_name) (same_record := same_record) (same_caller := same_caller) (within_ms := within_ms)) =>
      pure [({ (← (temper_policy.narrowed ctx record_name record_id record same_record same_caller within_ms)) with move_name := (some move_name) } : temper_policy.PastQuery)]
  | (.Since (trigger_move := trigger_move) (reset_move := reset_move) (same_record := same_record) (same_caller := same_caller) (within_ms := within_ms)) =>
      pure [({ (← (temper_policy.narrowed ctx record_name record_id none same_record same_caller within_ms)) with move_name := (some trigger_move), newest := true } : temper_policy.PastQuery), ({ (← (temper_policy.narrowed ctx record_name record_id none same_record same_caller none)) with move_name := (some reset_move), newest := true } : temper_policy.PastQuery)]
  | (.Previous (same_record := same_record) ..) =>
      pure [({ (← (temper_policy.narrowed ctx record_name record_id none same_record false none)) with newest := true } : temper_policy.PastQuery)]
  | (.CountAtLeast (record := record) (move_name := move_name) (same_caller := same_caller) (within_ms := within_ms) (limit := limit)) =>
      pure [({ (← (temper_policy.narrowed ctx record_name record_id record false same_caller (some within_ms))) with move_name := move_name, top := (Blood.toU64 (Blood.max limit (Blood.lit 0))) } : temper_policy.PastQuery)]
  | (.Not _) | (.And _ _) | (.Or _ _) =>
      pure []

-- pkg/policy/temporal.blood:28
def temper_policy.PastQuery.fits (q : temper_policy.PastQuery) (f : temper_policy.HistoryFact) : Blood.M Bool := do
  (do if (((((q.record matches none) || (q.record == (some f.record))) && ((q.record_id matches none) || (q.record_id == (some f.record_id)))) && ((q.move_name matches none) || (q.move_name == (some f.move_name)))) && ((q.caller_id matches none) || (q.caller_id == (some f.caller_id)))) then (do
      match q.since_ms with
      | (some «from») =>
          pure (Blood.ge f.at_ms «from»)
      | _ =>
          pure true) else pure false)

-- pkg/policy/temporal.blood:89
def temper_policy.newest (q : temper_policy.PastQuery) (history : (List temper_policy.HistoryFact)) : Blood.M (Option temper_policy.HistoryFact) := do
  let mut last : (Option temper_policy.HistoryFact) := none
  for f in history do
    if (!(← (temper_policy.PastQuery.fits q f))) then
      continue
    match last with
    | (some l) =>
        if (Blood.ge l.seq f.seq) then
          continue
    | _ =>
        pure ()
    last := (some f)
  pure last

-- pkg/policy/temporal.blood:101
def temper_policy.eval_temporal (clause : temper_ir.TemporalClause) (history : (List temper_policy.HistoryFact)) (ctx : temper_ir.Ctx) (record_name : String) (record_id : String) : Blood.M Bool := do
  let q ← (temper_policy.asked clause ctx record_name record_id)
  match clause with
  | (.Once ..) =>
      (Blood.any history (fun f => do
          (temper_policy.PastQuery.fits (← (Blood.at q (Blood.lit 0))) f)))
  | (.Since ..) =>
      let (some trigger) := (← (temper_policy.newest (← (Blood.at q (Blood.lit 0))) history))
        |
          return false
      pure (!(← (Blood.any history (fun f => do
          pure ((← (temper_policy.PastQuery.fits (← (Blood.at q (Blood.lit 1))) f)) && (Blood.gt f.seq trigger.seq))))))
  | (.Previous (move_name := move_name) ..) =>
      (do
          match (← (temper_policy.newest (← (Blood.at q (Blood.lit 0))) history)) with
          | (some last) =>
              if (last.move_name == move_name) then
                pure true
              else
                pure false
          | _ =>
              pure false)
  | (.CountAtLeast (limit := limit) ..) =>
      pure (Blood.ge (Blood.len (← (Blood.each history (fun f => do if (← (temper_policy.PastQuery.fits (← (Blood.at q (Blood.lit 0))) f)) then pure (some f.seq) else pure none)))) (Blood.toU64 (Blood.max limit (Blood.lit 0))))
  | (.Not a) =>
      pure (!(← (temper_policy.eval_temporal a history ctx record_name record_id)))
  | (.And a b) =>
      (do if (← (temper_policy.eval_temporal a history ctx record_name record_id)) then (temper_policy.eval_temporal b history ctx record_name record_id) else pure false)
  | (.Or a b) =>
      (do if (← (temper_policy.eval_temporal a history ctx record_name record_id)) then pure true else (temper_policy.eval_temporal b history ctx record_name record_id))

-- pkg/policy/temporal.blood:122
def temper_policy.counts_after (s : temper_ir.PolicyStmt) (history : (List temper_policy.HistoryFact)) (ctx : temper_ir.Ctx) (record_name : String) : Blood.M Bool := do
  match s.when_temporal with
  | (some t) =>
      if (!(← (temper_policy.eval_temporal t history ctx record_name ctx.own_id))) then
        return false
  | _ =>
      pure ()
  match s.unless_temporal with
  | (some t) =>
      if (← (temper_policy.eval_temporal t history ctx record_name ctx.own_id)) then
        return false
  | _ =>
      pure ()
  pure true

-- pkg/policy/eval.blood:18
def temper_policy.forbidden : Blood.M temper_policy.Decision := do
  pure (.Deny (reason := "ExplicitForbid: this caller is kept from doing this."))

-- pkg/policy/eval.blood:41
def temper_policy.who_permits (who : temper_ir.Who) (ctx : temper_ir.Ctx) : Blood.M Bool := do
  if (!(← (temper_policy.who_matches who ctx))) then
    return false
  let (some hired) := ctx.only_roles
    |
      return true
  match who with
  | (.HasRole role) =>
      pure (Blood.contains hired role)
  | (.CallerAgentOfKind _) =>
      pure true
  | _ =>
      pure false

-- pkg/policy/eval.blood:16
def temper_policy.no_permit : Blood.M temper_policy.Decision := do
  pure (.Deny (reason := "NoMatchingPermit: nothing lets this caller do this."))

-- pkg/policy/eval.blood:86
def temper_policy.decide (app : temper_ir.AppIr) (ctx : temper_ir.Ctx) (holding : (List String)) (covers : (temper_ir.What → Blood.M Bool)) (record_name : String := "") (live : (List temper_ir.PolicyStmt) := []) (past : (Option (List temper_policy.HistoryFact)) := none) : Blood.M temper_policy.Decision := do
  let mut permitted := false
  for i in (Blood.range (Blood.lit 0) (← (Blood.add (Blood.len app.statements) (Blood.len live)))) do
    let s ←
        if (Blood.lt i (Blood.len app.statements)) then
          (Blood.at app.statements i)
        else
          (Blood.at live (← (Blood.sub i (Blood.len app.statements))))
    if (← (do if (!(← (covers s.what))) then pure true else pure (!(← (temper_policy.who_matches s.who ctx))))) then
      continue
    let holds ←
        match s.when with
        | .Always =>
            pure true
        | (.WhenHolds name) =>
            (temper_policy.has_name holding name)
    if (!holds) then
      continue
    if (← (temper_ir.PolicyStmt.looks_back s)) then
      let counts ←
          match past with
          | (some facts) =>
              (temper_policy.counts_after s facts ctx record_name)
          | _ =>
              pure (s.decide matches .Forbid)
      if (!counts) then
        continue
    match s.decide with
    | .Forbid =>
        return (← (temper_policy.forbidden))
    | .Permit =>
        if (← (temper_policy.who_permits s.who ctx)) then
          permitted := true
  if permitted then
    pure .Allow
  else
    (temper_policy.no_permit)

-- pkg/policy/eval.blood:141
def temper_policy.is_move (what : temper_ir.What) (record_name : String) (move_name : String) : Blood.M Bool := do
  match what with
  | (.MovesOf (record := record) (moves := moves)) =>
      pure ((record == record_name) && (Blood.contains moves move_name))
  | _ =>
      pure false

-- pkg/policy/eval.blood:117
def temper_policy.decide_move (app : temper_ir.AppIr) (record_name : String) (move_name : String) (ctx : temper_ir.Ctx) (holding_predicates : (List String)) : Blood.M temper_policy.Decision := do
  (temper_policy.decide app ctx holding_predicates (covers := (fun what => do
      (temper_policy.is_move what record_name move_name))))

-- pkg/policy/eval.blood:129
def temper_policy.decide_move_with_history (app : temper_ir.AppIr) (live : (List temper_ir.PolicyStmt)) (record_name : String) (move_name : String) (ctx : temper_ir.Ctx) (holding_predicates : (List String)) (past : (List temper_policy.HistoryFact)) : Blood.M temper_policy.Decision := do
  (temper_policy.decide app ctx holding_predicates (covers := (fun what => do
      (temper_policy.is_move what record_name move_name))) record_name live (some past))

-- pkg/ir/ir.blood:433
def temper_ir.AppIr.find_record (app : temper_ir.AppIr) (name : String) : Blood.M (Option temper_ir.RecordIr) := do
  for i in (Blood.range (Blood.lit 0) (Blood.len app.records)) do
    if ((← (Blood.at app.records i)).name == name) then
      return (some (← (Blood.at app.records i)))
  pure none

-- pkg/ir/ir.blood:183
def temper_ir.RecordIr.find_field (r : temper_ir.RecordIr) (name : String) : Blood.M (Option temper_ir.FieldDecl) := do
  for i in (Blood.range (Blood.lit 0) (Blood.len r.fields)) do
    if ((← (Blood.at r.fields i)).name == name) then
      return (some (← (Blood.at r.fields i)))
  pure none

-- pkg/policy/eval.blood:163
def temper_policy.has_field (r : temper_ir.RecordIr) (name : String) : Blood.M Bool := do
  (do if (name == r.status_field) then pure true else pure (Option.isSome (← (temper_ir.RecordIr.find_field r name))))

-- pkg/policy/eval.blood:147
def temper_policy.decide_read_field (app : temper_ir.AppIr) (record_name : String) (field_name : String) (ctx : temper_ir.Ctx) (holding_predicates : (List String)) : Blood.M temper_policy.Decision := do
  let (some r) := (← (temper_ir.AppIr.find_record app record_name))
    |
      return (← (temper_policy.no_permit))
  if (!(← (temper_policy.has_field r field_name))) then
    return (← (temper_policy.no_permit))
  (temper_policy.decide app ctx holding_predicates (covers := (fun what => do
      match what with
      | (.ReadsOf (record := record) (all_fields := all_fields) (fields := fields)) =>
          pure ((record == record_name) && (all_fields || (Blood.contains fields field_name)))
      | _ =>
          pure false)))

-- pkg/policy/eval.blood:201
def temper_policy.is_change (what : temper_ir.What) (change : temper_ir.AppChangeKind) : Blood.M Bool := do
  match what with
  | (.ChangesOfApp kind) =>
      pure (kind == change)
  | _ =>
      pure false

-- pkg/policy/eval.blood:188
def temper_policy.decide_app_change (app : temper_ir.AppIr) (change : temper_ir.AppChangeKind) (ctx : temper_ir.Ctx) : Blood.M temper_policy.Decision := do
  if (Option.isSome ctx.only_roles) then
    return (← (temper_policy.no_permit))
  (temper_policy.decide app ctx [] (covers := (fun what => do
      (temper_policy.is_change what change))))

-- pkg/policy/eval.blood:194
def temper_policy.decide_app_change_with_history (app : temper_ir.AppIr) (live : (List temper_ir.PolicyStmt)) (change : temper_ir.AppChangeKind) (ctx : temper_ir.Ctx) (past : (List temper_policy.HistoryFact)) : Blood.M temper_policy.Decision := do
  if (Option.isSome ctx.only_roles) then
    return (← (temper_policy.no_permit))
  (temper_policy.decide app ctx [] (covers := (fun what => do
      (temper_policy.is_change what change))) "" live (some past))

-- pkg/policy/eval.blood:204
def temper_policy.decide_app_read (app : temper_ir.AppIr) (part : temper_ir.AppPart) (ctx : temper_ir.Ctx) : Blood.M temper_policy.Decision := do
  (temper_policy.decide app ctx [] (covers := (fun what => do
      match what with
      | (.ReadsOfApp named) =>
          pure (named == part)
      | _ =>
          pure false)))

-- pkg/policy/eval.blood:168
def temper_policy.field_names (r : temper_ir.RecordIr) : Blood.M (List String) := do
  let mut names := [r.status_field]
  for f in r.fields do
    names := (names ++ [f.name])
  pure names

-- pkg/policy/eval.blood:8
def temper_policy.Decision.is_allowed (d : temper_policy.Decision) : Blood.M Bool := do
  pure (d matches .Allow)

-- pkg/policy/eval.blood:175
def temper_policy.allowed_read_fields (app : temper_ir.AppIr) (record_name : String) (ctx : temper_ir.Ctx) (holding_predicates : (List String)) : Blood.M (List String) := do
  let (some r) := (← (temper_ir.AppIr.find_record app record_name))
    |
      return []
  (Blood.each (← (temper_policy.field_names r)) (fun name => do if (← (temper_policy.Decision.is_allowed (← (temper_policy.decide_read_field app record_name name ctx holding_predicates)))) then pure (some name) else pure none))

-- pkg/policy/temporal.blood:119
def temper_policy.may_lift (rule : temper_ir.PolicyStmt) (ctx : temper_ir.Ctx) : Blood.M Bool := do
  pure (!(← (do if (ctx.principal matches (.Agent ..)) then (temper_policy.who_matches rule.who ctx) else pure false)))

-- pkg/policy/eval.blood:11
def temper_policy.Decision.or (a : temper_policy.Decision) (b : temper_policy.Decision) : Blood.M temper_policy.Decision := do
  if (← (do if (a == (← (temper_policy.forbidden))) then pure true else pure (b == (← (temper_policy.forbidden))))) then
    return (← (temper_policy.forbidden))
  if (← (temper_policy.Decision.is_allowed a)) then
    pure a
  else
    pure b
