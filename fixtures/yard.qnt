// An automaton that starts by the clock, makes records of its own, keeps records inside records, and hears a
// sender that signs requests its own way.
module gate_record {
  import temper.* from "./temper"

  type GateId = Id
  type NoteId = Id
  type Spot = { row: int, name: str }
  type Phase = Open | Shut
  type Row = { phase: Phase, spot: Spot, rounds: int, next_to: Opt[GateId], heard: int, last: str }
  type Msg = DoWrite({ text: str }) | DoNudge(NoInput)
  type Ask = NoAsks
  type AddIn = { spot: Spot, next_to: Opt[GateId] }
  type ComeIn = { who: str, size: int }

  pure val record: RecordDecl = { name: "Gate", status: "phase" }
  pure val moves: List[MoveDecl[Phase]] = [
    { name: "add", from: FirstMove },
    { name: "round", from: Statuses([Open]) },
    { name: "shift", from: Statuses([Open]) },
    { name: "come", from: Statuses([Open]) },
    { name: "go", from: Statuses([Open]) },
    { name: "nudge", from: Statuses([Open]) },
    { name: "shut", from: Statuses([Open]) },
  ]
  pure val timers: List[TimerDecl] = [{ name: "night", fires: "round", when: CronAt({ schedule: "30 2 * * *", zone: "UTC" }) }]

  pure def add_guard(i: AddIn, c: Ctx): bool = true
  pure def add_apply(i: AddIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { phase: Open, spot: i.spot, rounds: 0, next_to: i.next_to, heard: 0, last: "" },
    follow: [ArmTimer({ timer: "night", input: DoRound(Nothing) })],
  }
  pure def round_guard(t: Row, i: NoInput, c: Ctx): bool = require(by_timer(c), "The clock makes its rounds.")
  pure def round_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, rounds: t.rounds + 1 },
    follow: [
      Make({ record: "Note", id: minted_id(c), msg: DoWrite({ text: format("round {}", [t.spot.name]) }), paths: no_paths }),
      Make({ record: "Note", id: minted_id(c), msg: DoWrite({ text: "all well" }), paths: no_paths }),
      MakeIfMissing({ record: "Note", id: own_id(c), msg: DoWrite({ text: "the first round" }), paths: no_paths }),
      SendToRecordIfAny({ to: t.next_to, msg: DoNudge(Nothing), paths: no_paths }),
    ],
  }
  pure def shift_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def shift_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { ...t, spot: { ...t.spot, row: t.spot.row + 1 } }, follow: [] }
  pure def come_guard(t: Row, i: ComeIn, c: Ctx): bool = require(i.size > 0, "Somebody comes.")
  pure def come_apply(t: Row, i: ComeIn, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { ...t, last: i.who, heard: t.heard + i.size }, follow: [] }
  pure def go_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def go_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { ...t, last: "" }, follow: [] }
  pure def nudge_guard(t: Row, i: NoInput, c: Ctx): bool = require(by_message(c), "The gate next to it says so.")
  pure def nudge_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { ...t, last: "nudged" }, follow: [] }
  pure def shut_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def shut_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { ...t, phase: Shut }, follow: [CancelTimer("night")] }
}

module note_record {
  import temper.* from "./temper"
  type Phase = | Written
  type Row = { phase: Phase, text: str }
  type Msg = NoMsgs
  type Ask = NoAsks
  type WriteIn = { text: str }
  pure val record: RecordDecl = { name: "Note", status: "phase" }
  pure val moves: List[MoveDecl[Phase]] = [{ name: "write", from: FirstMove }]
  pure def write_guard(i: WriteIn, c: Ctx): bool = true
  pure def write_apply(i: WriteIn, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { phase: Written, text: i.text }, follow: [] }
}

module yard {
  import temper.* from "./temper"
  import gate_record as gate_record
  import note_record as note_record

  pure val roles: List[str] = ["owner"]
  pure val modules: List[ModuleDecl] = [{ name: "check", source_hash: "dd44", form: VerifyingModule, input: "", answer: "" }]
  pure val doors: List[DoorDecl] = [
    KeyDoor({ name: "hook_key" }),
    RouteDoor({
      name: "visits", path: "/visits", middleware: "check", keys: ["hook_key"],
      params: [{ name: "header", value: "X-Their-Signature" }, { name: "prefix", value: "v1=" }, { name: "digest", value: "sha256" }],
      event_id: Some(FromHeader("X-Their-Event")),
      moves: [
        { when: [{ part: FromBody("/kind"), is: "visit" }, { part: FromBody("/data/0/open"), is: "true" }], move: "come", id: FromBody("/data/0/gate"),
          inputs: [{ field: "who", part: FromBody("/data/0/who") }, { field: "size", part: FromBody("/size") }] },
        { when: [{ part: FromHeader("X-Kind"), is: "leave" }], move: "go", id: FromBody("/gate"), inputs: [] },
      ],
    }),
  ]
  pure val statements: List[Statement] = [
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppPropose), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppDeploy), when: Always },
    { decide: Permit, who: HasRole("owner"), what: MovesOf({ record: "Gate", moves: ["add", "round", "shift", "nudge", "shut"] }), when: Always },
    { decide: Permit, who: HasRole("owner"), what: MovesOf({ record: "Note", moves: ["write"] }), when: Always },
    { decide: Permit, who: CallerHook, what: MovesOf({ record: "Gate", moves: ["come", "go"] }), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ReadsOf({ record: "Gate", fields: AllFields }), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ReadsOf({ record: "Note", fields: AllFields }), when: Always },
  ]
}
