// Photos whose picture staff send and guests may only read the title of, and memos, which have no file.
module photo_record {
  import temper.* from "./temper"

  type Place = Empty | Shown | Shut
  type Row = { place: Place, title: str, picture: Option[Blob] }
  type Msg = NoMsgs
  type Ask = NoAsks
  type OpenIn = { title: str }
  type ShowIn = { picture: Blob }

  pure val record: RecordDecl = { name: "Photo", status: "place" }
  pure val moves: List[MoveDecl[Place]] = [
    { name: "open", from: FirstMove },
    { name: "show", from: Statuses([Empty, Shown]) },
    { name: "shut", from: Statuses([Shown]) },
  ]

  pure def open_guard(i: OpenIn, c: Ctx): bool = true
  pure def open_apply(i: OpenIn, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { place: Empty, title: i.title, picture: None }, follow: [] }
  pure def show_guard(t: Row, i: ShowIn, c: Ctx): bool = true
  pure def show_apply(t: Row, i: ShowIn, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { ...t, place: Shown, picture: Some(i.picture) }, follow: [] }
  pure def shut_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def shut_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { ...t, place: Shut }, follow: [] }
}

module memo_record {
  import temper.* from "./temper"

  type Place = Kept | Dropped
  type Row = { place: Place, text: str }
  type Msg = NoMsgs
  type Ask = NoAsks
  type KeepIn = { text: str }

  pure val record: RecordDecl = { name: "Memo", status: "place" }
  pure val moves: List[MoveDecl[Place]] = [{ name: "keep", from: FirstMove }, { name: "drop", from: Statuses([Kept]) }]

  pure def keep_guard(i: KeepIn, c: Ctx): bool = true
  pure def keep_apply(i: KeepIn, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { place: Kept, text: i.text }, follow: [] }
  pure def drop_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def drop_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { ...t, place: Dropped }, follow: [] }
}

module album {
  import temper.* from "./temper"
  import photo_record as photo_record
  import memo_record as memo_record

  pure val roles: List[str] = ["owner"]
  pure val groups: List[str] = ["staff", "guests"]
  pure val modules: List[ModuleDecl] = []
  pure val doors: List[DoorDecl] = []
  pure val statements: List[Statement] = [
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppPropose), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppDeploy), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppDelete), when: Always },
    { decide: Permit, who: InGroup("staff"), what: MovesOf({ record: "Photo", moves: ["open", "show", "shut"] }), when: Always },
    { decide: Permit, who: InGroup("staff"), what: MovesOf({ record: "Memo", moves: ["keep", "drop"] }), when: Always },
    { decide: Permit, who: InGroup("staff"), what: ReadsOf({ record: "Photo", fields: AllFields }), when: Always },
    { decide: Permit, who: InGroup("staff"), what: ReadsOf({ record: "Memo", fields: AllFields }), when: Always },
    { decide: Permit, who: InGroup("guests"), what: ReadsOf({ record: "Photo", fields: OnlyFields(["title"]) }), when: Always },
  ]
}
