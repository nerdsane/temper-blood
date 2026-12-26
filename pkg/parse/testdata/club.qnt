// A reading club: rooms that keep their notes under them, and members who hold a role while they are in.
module note_record {
  import temper.* from "./temper"
  type NoteId = Id
  type Status = Written | Struck
  type Row = { status: Status, by: str, text: str, edits: int }
  type Msg = NoMsgs
  type Ask = NoAsks
  pure def open_to_all(t: Row, c: Ctx): bool = t.by != "staff"
  pure val record: RecordDecl = { name: "Note", status: "status" }
  pure val moves: List[MoveDecl[Status]] = [{ name: "strike", from: Statuses([Written]) }]
  pure val marks: List[Mark] = [ChildOf("Room")]
  pure val status_timers: List[StatusTimer[Status]] = [{ name: "fades", while_in: Written, after: hours(24), fires: "strike" }]
  pure def strike_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def strike_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { ...t, status: Struck }, follow: [] }
  val few_edits: bool = rule(every(note_record_rows, n => n.edits <= 2), "A note is edited twice at most.")
}
module room_record {
  import temper.* from "./temper"
  import note_record as note_record
  type RoomId = Id
  type Status = Open | Shut
  type Row = { status: Status, notes: int, last: str }
  type View = { id: RoomId, self: Row, note_record_rows: str -> note_record::Row }
  type SayIn = { by: str, words: List[str] }
  type EditIn = { key: str, text: str }
  type Msg = NoMsgs
  type Ask = NoAsks
  pure val record: RecordDecl = { name: "Room", status: "status" }
  pure val moves: List[MoveDecl[Status]] = [
    { name: "start", from: FirstMove },
    { name: "say", from: Statuses([Open]) },
    { name: "edit", from: Statuses([Open]) },
    { name: "shut", from: Statuses([Open]) },
  ]
  pure def key_of(n: int): str = format("n-{}", [as_text(n)])
  pure def start_guard(i: NoInput, c: Ctx): bool = true
  pure def start_apply(i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { status: Open, notes: 0, last: "" }, follow: [] }
  pure def say_guard(v: View, i: SayIn, c: Ctx): bool = and {
    require(i.words.length() > 1, "A note has two words or more."),
    require(v.self.notes < 3, "The room is full."),
  }
  pure def say_apply(v: View, i: SayIn, c: Ctx): Move[View, Do, Msg, Ask] = {
    next: { ...v,
      note_record_rows: v.note_record_rows.put(child_id(v.id, key_of(v.self.notes + 1)), {
        status: note_record::Written, by: i.by, text: i.words[0], edits: 0,
      }),
      self: { ...v.self, notes: v.self.notes + 1, last: i.words[1] },
    },
    follow: [],
  }
  pure def edit_guard(v: View, i: EditIn, c: Ctx): bool = and {
    require(v.note_record_rows.keys().contains(child_id(v.id, i.key)), "There is no such note."),
    require(v.note_record_rows.get(child_id(v.id, i.key)).edits < 2, "A note is edited twice at most."),
  }
  pure def edit_apply(v: View, i: EditIn, c: Ctx): Move[View, Do, Msg, Ask] = {
    val cid = child_id(v.id, i.key)
    val note = v.note_record_rows.get(cid)
    {
      next: { ...v,
        note_record_rows: v.note_record_rows.set(cid, { ...note, text: i.text, edits: note.edits + 1 }),
        self: { ...v.self, last: note.text },
      },
      follow: [],
    }
  }
  pure def shut_guard(v: View, i: NoInput, c: Ctx): bool = true
  pure def shut_apply(v: View, i: NoInput, c: Ctx): Move[View, Do, Msg, Ask] = { next: { ...v, self: { ...v.self, status: Shut } }, follow: [] }
}
module member_record {
  import temper.* from "./temper"
  type MemberId = Id
  type Status = In | Out
  type Row = { status: Status, user: User, told: bool }
  type JoinIn = { user: User, until: Option[Time] }
  type Msg = NoMsgs
  type Ask = NoAsks
  pure val record: RecordDecl = { name: "Member", status: "status" }
  pure val moves: List[MoveDecl[Status]] = [
    { name: "join", from: FirstMove }, { name: "leave", from: Statuses([In]) }, { name: "tell", from: Statuses([In, Out]) },
  ]
  pure val told: Paths = { applied: Some("tell"), failed: None, unknown: None, refused: None }
  pure def join_guard(i: JoinIn, c: Ctx): bool = true
  pure def join_apply(i: JoinIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { status: In, user: i.user, told: false },
    follow: [GiveGrant({ holder: i.user, what: GrantRole("reader"), scope: None, expiry: i.until, budget: None, paths: told })],
  }
  pure def leave_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def leave_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Out },
    follow: [TakeGrant({ holder: t.user, what: GrantRole("reader"), scope: None, expiry: None, budget: None, paths: no_paths })],
  }
  pure def tell_guard(t: Row, i: NoInput, c: Ctx): bool = require(not(t.told), "They know.")
  pure def tell_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { ...t, told: true }, follow: [] }
}
module club {
  import temper.* from "./temper"
  import note_record as note_record
  import room_record as room_record
  import member_record as member_record
  type Line = { by: str, words: List[str] }
  type CountIn = { lines: List[Line], room: room_record::RoomId }
  type CountOut = { words: int }
  pure val modules: List[ModuleDecl] = [
    { name: "count_words", source_hash: "@count_words.rs", form: PureModule, input: "CountIn", answer: "CountOut", constraints: [] },
    { name: "tally", source_hash: "bb22", form: PureModule, input: "CountOut", answer: "CountOut", constraints: [] },
    { name: "sign", source_hash: "@sign.rs", form: SigningModule, input: "", answer: "", constraints: [] },
  ]
  pure val roles: List[str] = ["owner", "reader"]
  pure val statements: List[Statement] = [
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppPropose), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppDeploy), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppGiveGrant), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppTakeGrant), when: Always },
    { decide: Permit, who: HasRole("owner"), what: MovesOf({ record: "Room", moves: ["start", "say", "edit", "shut"] }), when: Always },
    { decide: Permit, who: HasRole("owner"), what: MovesOf({ record: "Member", moves: ["join", "leave", "tell"] }), when: Always },
    { decide: Permit, who: HasRole("owner"), what: MovesOf({ record: "Note", moves: ["strike"] }), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ReadsOf({ record: "Room", fields: AllFields }), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ReadsOf({ record: "Note", fields: AllFields }), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ReadsOf({ record: "Member", fields: AllFields }), when: Always },
    { decide: Permit, who: HasRole("reader"), what: ReadsOf({ record: "Note", fields: OnlyFields(["status", "text"]) }), when: WhenHolds("open_to_all") },
  ]
}
