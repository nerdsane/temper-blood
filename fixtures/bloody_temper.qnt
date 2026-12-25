module wave_record {
  import temper.* from "./temper"

  type WaveId = Id
  type Phase = Queued | Running | Shipped | Paused
  type Row = {
    phase: Phase,
    title: str,
    wave_order: int,
    owner_label: str,
    headline: str,
    summary: str,
    repo_ref: str,
    tests_passed: int,
    states_proved: int,
    lines_of_blood: int,
  }
  type Msg = NoMsgs
  type Ask = NoAsks
  type PlanIn = {
    title: str,
    wave_order: int,
    owner_label: str,
    headline: str,
    summary: str,
  }
  type ProgressIn = {
    headline: str,
    summary: str,
    repo_ref: str,
    tests_passed: int,
    states_proved: int,
    lines_of_blood: int,
  }
  type ShipIn = {
    headline: str,
    summary: str,
    repo_ref: str,
    tests_passed: int,
    states_proved: int,
    lines_of_blood: int,
  }

  pure val record: RecordDecl = { name: "Wave", status: "phase" }
  pure val moves: List[MoveDecl[Phase]] = [
    { name: "plan", from: FirstMove },
    { name: "begin", from: Statuses([Queued, Paused]) },
    { name: "update_progress", from: Statuses([Queued, Running, Shipped]) },
    { name: "ship", from: Statuses([Running]) },
    { name: "pause", from: Statuses([Running]) },
    { name: "reopen", from: Statuses([Shipped]) },
  ]
  pure val marks: List[Mark] = [
    Indexed("wave_order"),
    Indexed("title"),
    Indexed("headline"),
    StatusSays({ status: "Queued", says: "Queued" }),
    StatusSays({ status: "Running", says: "Running" }),
    StatusSays({ status: "Shipped", says: "Shipped" }),
    StatusSays({ status: "Paused", says: "Paused" }),
    MoveSays({ move: "plan", says: "Plan wave" }),
    MoveSays({ move: "begin", says: "Start wave" }),
    MoveSays({ move: "update_progress", says: "Update numbers" }),
    MoveSays({ move: "ship", says: "Mark shipped" }),
    MoveSays({ move: "pause", says: "Pause wave" }),
    MoveSays({ move: "reopen", says: "Reopen wave" }),
    FieldSays({ field: "title", says: "Wave" }),
    FieldSays({ field: "wave_order", says: "Sequence" }),
    FieldSays({ field: "owner_label", says: "Runner" }),
    FieldSays({ field: "headline", says: "Headline" }),
    FieldSays({ field: "summary", says: "Summary" }),
    FieldSays({ field: "repo_ref", says: "Commit or artifact" }),
    FieldSays({ field: "tests_passed", says: "Tests passed" }),
    FieldSays({ field: "states_proved", says: "Proved states" }),
    FieldSays({ field: "lines_of_blood", says: "Lines of Blood" }),
  ]

  pure def plan_guard(i: PlanIn, c: Ctx): bool = and {
    require(i.title != "", "A wave needs a title."),
    require(i.headline != "", "A wave needs a one-line headline."),
    require(i.wave_order >= 1, "Wave order starts at one."),
  }
  pure def plan_apply(i: PlanIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      phase: Queued,
      title: i.title,
      wave_order: i.wave_order,
      owner_label: i.owner_label,
      headline: i.headline,
      summary: i.summary,
      repo_ref: "",
      tests_passed: 0,
      states_proved: 0,
      lines_of_blood: 0,
    },
    follow: [],
  }

  pure def begin_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def begin_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, phase: Running },
    follow: [],
  }

  pure def update_progress_guard(t: Row, i: ProgressIn, c: Ctx): bool = and {
    require(i.headline != "", "Headline cannot be empty."),
    require(i.tests_passed >= 0, "Tests passed cannot be negative."),
    require(i.states_proved >= 0, "Proved states cannot be negative."),
    require(i.lines_of_blood >= 0, "Lines of Blood cannot be negative."),
    require(t.phase != Shipped or i.repo_ref != "", "A shipped wave keeps its commit or artifact reference."),
  }
  pure def update_progress_apply(t: Row, i: ProgressIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      ...t,
      headline: i.headline,
      summary: i.summary,
      repo_ref: i.repo_ref,
      tests_passed: i.tests_passed,
      states_proved: i.states_proved,
      lines_of_blood: i.lines_of_blood,
    },
    follow: [],
  }

  pure def ship_guard(t: Row, i: ShipIn, c: Ctx): bool = and {
    require(i.headline != "", "Headline cannot be empty."),
    require(i.repo_ref != "", "Record the commit or artifact reference before shipping."),
    require(i.tests_passed >= 0, "Tests passed cannot be negative."),
    require(i.states_proved >= 0, "Proved states cannot be negative."),
    require(i.lines_of_blood >= 0, "Lines of Blood cannot be negative."),
  }
  pure def ship_apply(t: Row, i: ShipIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      ...t,
      phase: Shipped,
      headline: i.headline,
      summary: i.summary,
      repo_ref: i.repo_ref,
      tests_passed: i.tests_passed,
      states_proved: i.states_proved,
      lines_of_blood: i.lines_of_blood,
    },
    follow: [],
  }

  pure def pause_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def pause_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, phase: Paused },
    follow: [],
  }

  pure def reopen_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def reopen_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, phase: Running },
    follow: [],
  }

  val counts_non_negative: bool = rule(
    every(wave_record_rows, w => w.tests_passed >= 0 and w.states_proved >= 0 and w.lines_of_blood >= 0),
    "Verified test, proof, and line counts never drop below zero.",
  )
  val shipped_has_ref: bool = rule(
    every(wave_record_rows, w => (w.phase == Shipped) implies (w.repo_ref != "")),
    "A shipped wave always carries a commit or artifact reference.",
  )
  // temper:generated begin
  // temper:generated end
}

module dispatch_record {
  import temper.* from "./temper"

  type DispatchId = Id
  type Status = Live | Pinned | Archived
  type Row = {
    status: Status,
    seq: int,
    title: str,
    wave_label: str,
    tag: str,
    lead: str,
    body: str,
    metric_line: str,
    commit_ref: str,
    author_note: str,
  }
  type Msg = NoMsgs
  type Ask = NoAsks
  type PublishIn = {
    seq: int,
    title: str,
    wave_label: str,
    tag: str,
    lead: str,
    body: str,
    metric_line: str,
    commit_ref: str,
  }
  type ReviseIn = {
    title: str,
    lead: str,
    body: str,
    metric_line: str,
    commit_ref: str,
  }
  type NoteIn = {
    author_note: str,
  }

  pure val record: RecordDecl = { name: "Dispatch", status: "status" }
  pure val moves: List[MoveDecl[Status]] = [
    { name: "publish", from: FirstMove },
    { name: "revise", from: Statuses([Live, Pinned]) },
    { name: "pin", from: Statuses([Live]) },
    { name: "unpin", from: Statuses([Pinned]) },
    { name: "add_note", from: Statuses([Live, Pinned]) },
    { name: "archive", from: Statuses([Live, Pinned]) },
    { name: "restore", from: Statuses([Archived]) },
  ]
  pure val marks: List[Mark] = [
    Indexed("seq"),
    Indexed("title"),
    Indexed("wave_label"),
    Indexed("tag"),
    Indexed("lead"),
    StatusSays({ status: "Live", says: "Live" }),
    StatusSays({ status: "Pinned", says: "Pinned" }),
    StatusSays({ status: "Archived", says: "Archived" }),
    MoveSays({ move: "publish", says: "Publish dispatch" }),
    MoveSays({ move: "revise", says: "Revise dispatch" }),
    MoveSays({ move: "pin", says: "Pin to top" }),
    MoveSays({ move: "unpin", says: "Unpin" }),
    MoveSays({ move: "add_note", says: "Leave a note" }),
    MoveSays({ move: "archive", says: "Archive" }),
    MoveSays({ move: "restore", says: "Restore to live" }),
    FieldSays({ field: "seq", says: "Dispatch number" }),
    FieldSays({ field: "title", says: "Title" }),
    FieldSays({ field: "wave_label", says: "Wave" }),
    FieldSays({ field: "tag", says: "Kind" }),
    FieldSays({ field: "lead", says: "Lead line" }),
    FieldSays({ field: "body", says: "Dispatch body" }),
    FieldSays({ field: "metric_line", says: "Verified numbers" }),
    FieldSays({ field: "commit_ref", says: "Commit or artifact" }),
    FieldSays({ field: "author_note", says: "Owner note" }),
  ]

  pure def publish_guard(i: PublishIn, c: Ctx): bool = and {
    require(i.seq >= 1, "Dispatch number starts at one."),
    require(i.title != "", "A dispatch needs a title."),
    require(i.lead != "", "A dispatch needs a lead line."),
    require(i.body != "", "A dispatch needs a body."),
  }
  pure def publish_apply(i: PublishIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      status: Live,
      seq: i.seq,
      title: i.title,
      wave_label: i.wave_label,
      tag: i.tag,
      lead: i.lead,
      body: i.body,
      metric_line: i.metric_line,
      commit_ref: i.commit_ref,
      author_note: "",
    },
    follow: [],
  }

  pure def revise_guard(t: Row, i: ReviseIn, c: Ctx): bool = and {
    require(i.title != "", "Title cannot be empty."),
    require(i.lead != "", "Lead line cannot be empty."),
    require(i.body != "", "Body cannot be empty."),
  }
  pure def revise_apply(t: Row, i: ReviseIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      ...t,
      title: i.title,
      lead: i.lead,
      body: i.body,
      metric_line: i.metric_line,
      commit_ref: i.commit_ref,
    },
    follow: [],
  }

  pure def pin_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def pin_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Pinned },
    follow: [],
  }

  pure def unpin_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def unpin_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Live },
    follow: [],
  }

  pure def add_note_guard(t: Row, i: NoteIn, c: Ctx): bool =
    require(i.author_note != "", "Write a short note before saving.")
  pure def add_note_apply(t: Row, i: NoteIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, author_note: i.author_note },
    follow: [],
  }

  pure def archive_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def archive_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Archived },
    follow: [],
  }

  pure def restore_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def restore_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Live },
    follow: [],
  }

  val dispatch_has_headline: bool = rule(
    every(dispatch_record_rows, d => d.title != "" and d.lead != ""),
    "Every live dispatch carries a title and a lead line.",
  )
  val seq_positive: bool = rule(
    every(dispatch_record_rows, d => d.seq >= 1),
    "Every dispatch has a positive sequence number.",
  )
  // temper:generated begin
  // temper:generated end
}

module blood_temper {
  import temper.* from "./temper"
  import wave_record as wave_record
  import dispatch_record as dispatch_record

  pure val roles: List[str] = ["owner"]
  pure val statements: List[Statement] = [
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppPropose), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppDeploy), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppGiveGrant), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppTakeGrant), when: Always },
    { decide: Permit, who: HasRole("owner"), what: MovesOf({ record: "Wave", moves: ["plan", "begin", "update_progress", "ship", "pause", "reopen"] }), when: Always },
    { decide: Permit, who: CallerAgent, what: MovesOf({ record: "Wave", moves: ["plan", "begin", "update_progress", "ship", "pause", "reopen"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: ReadsOf({ record: "Wave", fields: AllFields }), when: Always },
    { decide: Permit, who: CallerAgent, what: ReadsOf({ record: "Wave", fields: AllFields }), when: Always },
    { decide: Permit, who: HasRole("owner"), what: MovesOf({ record: "Dispatch", moves: ["publish", "revise", "pin", "unpin", "add_note", "archive", "restore"] }), when: Always },
    { decide: Permit, who: CallerAgent, what: MovesOf({ record: "Dispatch", moves: ["publish", "revise", "pin", "unpin", "add_note", "archive", "restore"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: ReadsOf({ record: "Dispatch", fields: AllFields }), when: Always },
    { decide: Permit, who: CallerAgent, what: ReadsOf({ record: "Dispatch", fields: AllFields }), when: Always },
  ]
  // temper:generated begin
  // temper:generated end
}
