module probe_record {
  import temper.* from "./temper"

  type ProbeId = Id
  type Phase = Idle | Checking | Escalated | Halted | Resolved
  type Row = {
    phase: Phase,
    title: str,
    budget: int,
    spent: int,
    retries: int,
    max_retries: int,
    halted: bool,
    last_score: int,
  }
  type Msg = NoMsgs
  type Ask = { method: str, path: str, body: str }
  type CreateIn = { title: str, budget: int, max_retries: int }
  type CheckDoneIn = { score: int, cost: int }
  type ActIn = { cost: int }

  pure val record: RecordDecl = { name: "Probe", status: "phase" }
  pure val moves: List[MoveDecl[Phase]] = [
    { name: "create", from: FirstMove },
    { name: "tick_check", from: Statuses([Idle]) },
    { name: "check_ok", from: Statuses([Checking]) },
    { name: "check_alert", from: Statuses([Checking]) },
    { name: "check_failed", from: Statuses([Checking]) },
    { name: "remediate", from: Statuses([Escalated]) },
    { name: "halt", from: Statuses([Idle, Checking, Escalated]) },
    { name: "resume", from: Statuses([Halted]) },
    { name: "resolve", from: Statuses([Idle, Escalated, Halted]) },
  ]
  pure val timers: List[TimerDecl] = [
    { name: "poll_cycle", fires: "tick_check", when: WaitFor(seconds(5)) },
  ]
  pure val status_timers: List[StatusTimer[Phase]] = [
    { name: "check_timeout", while_in: Checking, after: seconds(15), fires: "check_failed" },
  ]
  pure val probe_paths: Paths = {
    applied: Some("check_ok"),
    failed: Some("check_failed"),
    unknown: Some("check_failed"),
    refused: Some("check_failed"),
  }
  pure val marks: List[Mark] = [
    Indexed("title"),
    Indexed("spent"),
    StatusSays({ status: "Idle", says: "Watching" }),
    StatusSays({ status: "Checking", says: "Checking" }),
    StatusSays({ status: "Escalated", says: "Needs action" }),
    StatusSays({ status: "Halted", says: "Halted" }),
    StatusSays({ status: "Resolved", says: "Resolved" }),
    MoveSays({ move: "create", says: "Start watchdog" }),
    MoveSays({ move: "remediate", says: "Spend budget to remediate" }),
    MoveSays({ move: "halt", says: "Trip circuit breaker" }),
    MoveSays({ move: "resume", says: "Resume watchdog" }),
    MoveSays({ move: "resolve", says: "Close watchdog" }),
  ]

  pure def create_guard(i: CreateIn, c: Ctx): bool = and {
    require(i.title != "", "A watchdog needs a title."),
    require(i.budget >= 0, "Budget cannot be negative."),
    require(i.max_retries >= 1, "At least one retry is required."),
  }
  pure def create_apply(i: CreateIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      phase: Idle,
      title: i.title,
      budget: i.budget,
      spent: 0,
      retries: 0,
      max_retries: i.max_retries,
      halted: false,
      last_score: 100,
    },
    follow: [ArmTimer({ timer: "poll_cycle", input: DoTick_check(Nothing) })],
  }

  pure def tick_check_guard(t: Row, i: NoInput, c: Ctx): bool = and {
    require(by_timer(c), "Only the durable poll timer starts a check."),
    require(not(t.halted), "Halted watchdogs never run checks."),
  }
  pure def tick_check_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, phase: Checking },
    follow: [
      CallOutside({
        destination: "target_health",
        request: { method: "GET", path: "/health", body: "" },
        paths: probe_paths,
      }),
    ],
  }

  pure def check_ok_guard(t: Row, i: CheckDoneIn, c: Ctx): bool = and {
    require(by_effect_answer(c), "Only a probe answer completes a check."),
    require(i.cost >= 0, "Cost cannot be negative."),
    require(t.spent + i.cost <= t.budget, "Check cost fits inside the hard budget."),
  }
  pure def check_ok_apply(t: Row, i: CheckDoneIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, phase: Idle, spent: t.spent + i.cost, retries: 0, last_score: i.score },
    follow: [ArmTimer({ timer: "poll_cycle", input: DoTick_check(Nothing) })],
  }

  pure def check_alert_guard(t: Row, i: CheckDoneIn, c: Ctx): bool = and {
    require(by_effect_answer(c) or by_request(c), "Only a probe answer or operator triggers an alert."),
    require(i.cost >= 0, "Cost cannot be negative."),
    require(t.spent + i.cost <= t.budget, "Alert cost fits inside the hard budget."),
  }
  pure def check_alert_apply(t: Row, i: CheckDoneIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, phase: Escalated, spent: t.spent + i.cost, last_score: i.score },
    follow: [],
  }

  pure def check_failed_guard(t: Row, i: NoInput, c: Ctx): bool =
    require(by_timer(c) or by_effect_answer(c), "Only a timeout or failed call marks a check failed.")
  pure def check_failed_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: if (t.retries + 1 >= t.max_retries) {
      ...t,
      phase: Halted,
      retries: t.max_retries,
      halted: true,
    } else {
      ...t,
      phase: Idle,
      retries: t.retries + 1,
    },
    follow: if (t.retries + 1 >= t.max_retries) {
      [CancelTimer("poll_cycle")]
    } else {
      [ArmTimer({ timer: "poll_cycle", input: DoTick_check(Nothing) })]
    },
  }

  pure def remediate_guard(t: Row, i: ActIn, c: Ctx): bool = and {
    require(not(t.halted), "Halted watchdogs never spend budget."),
    require(i.cost > 0, "Remediation cost must be positive."),
    require(t.spent + i.cost <= t.budget, "Remediation cannot exceed the hard budget ceiling."),
  }
  pure def remediate_apply(t: Row, i: ActIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, phase: Idle, spent: t.spent + i.cost, retries: 0 },
    follow: [ArmTimer({ timer: "poll_cycle", input: DoTick_check(Nothing) })],
  }

  pure def halt_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def halt_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, phase: Halted, halted: true },
    follow: [CancelTimer("poll_cycle")],
  }

  pure def resume_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def resume_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, phase: Idle, halted: false, retries: 0 },
    follow: [ArmTimer({ timer: "poll_cycle", input: DoTick_check(Nothing) })],
  }

  pure def resolve_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def resolve_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, phase: Resolved },
    follow: [CancelTimer("poll_cycle")],
  }

  val within_budget: bool = rule(
    every(probe_record_rows, p => p.spent >= 0 and p.spent <= p.budget),
    "Spent budget never drops below zero or exceeds the hard ceiling.",
  )
  val retries_bounded: bool = rule(
    every(probe_record_rows, p => p.retries >= 0 and p.retries <= p.max_retries),
    "Retry count never exceeds the configured retry limit.",
  )
  val halted_flag_matches: bool = rule(
    every(probe_record_rows, p => (p.phase == Halted) implies p.halted),
    "A halted watchdog always carries its circuit-breaker flag.",
  )
}

module watchloop {
  import temper.* from "./temper"
  import probe_record as probe_record

  pure val modules: List[ModuleDecl] = [
    { name: "door_auth", source_hash: "a7c91e04b51288f0", form: SigningModule },
  ]
  pure val doors: List[DoorDecl] = [
    KeyDoor({ name: "probe_token" }),
    DestinationDoor({
      name: "target_health",
      deadline: seconds(10),
      honours_keys: true,
      may_carry_personal_data: false,
      keeps_keys_for: None,
      status_query: None,
      at_most_once: false,
      reach: ReachEndpoint({ scheme: SecureHttp, host: "status.example.com", port: 443, path_prefix: "/", streamed: None }),
      middleware: Some("door_auth"),
      params: [],
      keys: ["probe_token"],
    }),
  ]
  pure val roles: List[str] = ["owner"]
  pure val statements: List[Statement] = [
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppPropose), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppDeploy), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppGiveGrant), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppTakeGrant), when: Always },
    { decide: Permit, who: HasRole("owner"), what: MovesOf({ record: "Probe", moves: ["create", "tick_check", "check_ok", "check_alert", "check_failed", "remediate", "halt", "resume", "resolve"] }), when: Always },
    { decide: Permit, who: CallerAgent, what: MovesOf({ record: "Probe", moves: ["create", "tick_check", "check_ok", "check_alert", "check_failed", "remediate", "halt", "resume", "resolve"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: ReadsOf({ record: "Probe", fields: AllFields }), when: Always },
    { decide: Permit, who: CallerAgent, what: ReadsOf({ record: "Probe", fields: AllFields }), when: Always },
  ]
}
