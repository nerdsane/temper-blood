// A kind of note that kim and lee read different halves of. A judge reads none that is sealed, by a rule
// about the note itself.
module note_record {
  import temper.* from "./temper"

  type Place = Open | Sealed
  type Row = { place: Place, title: str, mark: int, left: str, right: str, writer: User }
  type Msg = NoMsgs
  type Ask = NoAsks
  type WriteIn = { title: str, mark: int }

  pure val record: RecordDecl = { name: "Note", status: "place" }
  pure val moves: List[MoveDecl[Place]] = [
    { name: "write", from: FirstMove },
    { name: "seal", from: Statuses([Open]) },
  ]

  pure def write_guard(i: WriteIn, c: Ctx): bool = true
  pure def write_apply(i: WriteIn, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { place: Open, title: i.title, mark: i.mark, left: "L", right: "R", writer: caller_user(c) }, follow: [] }
  pure def seal_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def seal_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { ...t, place: Sealed }, follow: [] }

  pure def is_open(t: Row, c: Ctx): bool = t.place == Open
  pure def is_writer(t: Row, c: Ctx): bool = Some(t.writer) == acting_for(c)
}

module notes {
  import temper.* from "./temper"
  import note_record as note_record

  pure val roles: List[str] = ["owner", "scribe", "judge"]
  pure val groups: List[str] = ["lefts", "rights", "others"]
  pure val modules: List[ModuleDecl] = []
  pure val doors: List[DoorDecl] = []
  pure val statements: List[Statement] = [
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppPropose), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppDeploy), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppDelete), when: Always },
    { decide: Permit, who: HasRole("scribe"), what: MovesOf({ record: "Note", moves: ["write"] }), when: Always },
    { decide: Permit, who: HasRole("scribe"), what: MovesOf({ record: "Note", moves: ["seal"] }), when: WhenHolds("is_writer") },
    { decide: Permit, who: HasRole("scribe"), what: ReadsOf({ record: "Note", fields: AllFields }), when: Always },
    { decide: Permit, who: InGroup("lefts"), what: ReadsOf({ record: "Note", fields: OnlyFields(["title", "mark", "left"]) }), when: Always },
    { decide: Permit, who: InGroup("rights"), what: ReadsOf({ record: "Note", fields: OnlyFields(["title", "right"]) }), when: Always },
    { decide: Permit, who: InGroup("others"), what: ReadsOf({ record: "Note", fields: OnlyFields(["mark"]) }), when: Always },
    { decide: Permit, who: HasRole("judge"), what: ReadsOf({ record: "Note", fields: AllFields }), when: WhenHolds("is_open") },
  ]
}
