// UniKon as an automaton. The catalog says which automatons there are and at which version, a proposal is a change
// that someone asks for while an automaton runs, and a workspace is the room its people are in.
module catalog_record {
  import temper.* from "./temper"

  type EntryId = Id
  type Status = Draft | Live | Archived
  type Row = {
    status: Status,
    slug: str,
    title: str,
    summary: str,
    spec_source: str,
    surface_title: str,
    live_version: int,
    bundle_hash: str,
    owner_label: str,
    updated_at: Time,
  }
  type Msg = NoMsgs
  type Ask = NoAsks
  type RegisterIn = {
    slug: str,
    title: str,
    summary: str,
    spec_source: str,
    surface_title: str,
    live_version: int,
    bundle_hash: str,
    owner_label: str,
  }
  type EvolveIn = { summary: str, spec_source: str, live_version: int, bundle_hash: str }

  pure val record: RecordDecl = { name: "CatalogEntry", status: "status" }
  pure val moves: List[MoveDecl[Status]] = [
    { name: "register", from: FirstMove },
    { name: "evolve_entry", from: Statuses([Live]) },
    { name: "archive", from: Statuses([Live]) },
    { name: "restore", from: Statuses([Archived]) },
  ]
  pure val marks: List[Mark] = [
    Indexed("slug"),
    Indexed("updated_at"),
    StatusSays({ status: "Draft", says: "Not running yet" }),
    StatusSays({ status: "Live", says: "Running" }),
    StatusSays({ status: "Archived", says: "Put away" }),
    MoveSays({ move: "register", says: "Add to the catalog" }),
    MoveSays({ move: "evolve_entry", says: "Record a new version" }),
    MoveSays({ move: "archive", says: "Put away" }),
    MoveSays({ move: "restore", says: "Bring back" }),
  ]

  // What a record has in a field that a later version adds. Every record has the others already.
  pure val initial: Row = {
    status: Draft,
    slug: "",
    title: "Untitled",
    summary: "",
    spec_source: "",
    surface_title: "",
    live_version: 1,
    bundle_hash: "",
    owner_label: "",
    updated_at: 0,
  }

  // Anyone may see what is running. What was put away is for people who are signed in.
  pure def is_public(t: Row, c: Ctx): bool = t.status == Live

  pure def register_guard(i: RegisterIn, c: Ctx): bool = and {
    require(i.slug != "", "An entry needs the automaton's name."),
    require(i.title != "", "An entry needs a title."),
    require(i.live_version >= 1, "An automaton's first version is 1."),
  }
  pure def register_apply(i: RegisterIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      status: Live,
      slug: i.slug,
      title: i.title,
      summary: i.summary,
      spec_source: i.spec_source,
      surface_title: i.surface_title,
      live_version: i.live_version,
      bundle_hash: i.bundle_hash,
      owner_label: i.owner_label,
      updated_at: now(c),
    },
    follow: [],
  }

  pure def evolve_entry_guard(t: Row, i: EvolveIn, c: Ctx): bool =
    require(i.live_version > t.live_version, "The catalog has this version or a later one already.")
  pure def evolve_entry_apply(t: Row, i: EvolveIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      ...t,
      summary: i.summary,
      spec_source: i.spec_source,
      live_version: i.live_version,
      bundle_hash: i.bundle_hash,
      updated_at: now(c),
    },
    follow: [],
  }

  pure def archive_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def archive_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Archived, updated_at: now(c) },
    follow: [],
  }

  pure def restore_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def restore_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Live, updated_at: now(c) },
    follow: [],
  }

  val live_version_positive: bool = rule(
    every(catalog_record_rows, e => e.live_version >= 1),
    "Every automaton in the catalog has a version, and the first is 1.",
  )
  val live_has_title: bool = rule(
    every(catalog_record_rows, e => e.title != ""),
    "Every automaton in the catalog has a title.",
  )
  pure def version_never_decreases(before: Row, after: Row): bool =
    step_rule(after.live_version >= before.live_version, "The catalog never goes back to an earlier version.")
}

module proposal_record {
  import temper.* from "./temper"

  type ProposalId = Id
  type Status = Proposed | Applied | Refused
  type ChangeKind = Spec | Module | Surface
  type Row = {
    status: Status,
    target_slug: str,
    author_name: str,
    kind: ChangeKind,
    rationale: str,
    proposed_code: str,
    result_note: str,
    resulting_version: int,
    proposed_at: Time,
  }
  type Msg = NoMsgs
  type Ask = NoAsks
  type ProposeIn = { target_slug: str, author_name: str, kind: ChangeKind, rationale: str, proposed_code: str }
  type AppliedIn = { resulting_version: int, result_note: str }
  type RefusedIn = { result_note: str }

  pure val record: RecordDecl = { name: "Proposal", status: "status" }
  pure val moves: List[MoveDecl[Status]] = [
    { name: "propose", from: FirstMove },
    { name: "mark_applied", from: Statuses([Proposed]) },
    { name: "mark_refused", from: Statuses([Proposed]) },
  ]
  pure val marks: List[Mark] = [
    Indexed("target_slug"),
    Indexed("proposed_at"),
    StatusSays({ status: "Proposed", says: "Being checked" }),
    StatusSays({ status: "Applied", says: "Running" }),
    StatusSays({ status: "Refused", says: "Breaks a rule" }),
    MoveSays({ move: "propose", says: "Propose a change" }),
    MoveSays({ move: "mark_applied", says: "Say that it runs" }),
    MoveSays({ move: "mark_refused", says: "Say why it was refused" }),
  ]

  pure val initial: Row = {
    status: Proposed,
    target_slug: "",
    author_name: "",
    kind: Spec,
    rationale: "",
    proposed_code: "",
    result_note: "",
    resulting_version: 0,
    proposed_at: 0,
  }

  pure def propose_guard(i: ProposeIn, c: Ctx): bool = and {
    require(i.target_slug != "", "A proposal names the automaton it changes."),
    require(i.author_name != "", "A proposal says who makes it."),
    require(i.proposed_code != "", "A proposal holds the change itself."),
  }
  pure def propose_apply(i: ProposeIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      status: Proposed,
      target_slug: i.target_slug,
      author_name: i.author_name,
      kind: i.kind,
      rationale: i.rationale,
      proposed_code: i.proposed_code,
      result_note: "",
      resulting_version: 0,
      proposed_at: now(c),
    },
    follow: [],
  }

  pure def mark_applied_guard(t: Row, i: AppliedIn, c: Ctx): bool = and {
    require(i.resulting_version >= 1, "A change that runs has a version."),
    require(i.result_note != "", "Say what came of the change."),
  }
  pure def mark_applied_apply(t: Row, i: AppliedIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Applied, resulting_version: i.resulting_version, result_note: i.result_note },
    follow: [],
  }

  pure def mark_refused_guard(t: Row, i: RefusedIn, c: Ctx): bool =
    require(i.result_note != "", "Say why the change was refused.")
  pure def mark_refused_apply(t: Row, i: RefusedIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Refused, result_note: i.result_note },
    follow: [],
  }

  val applied_has_version: bool = rule(
    every(proposal_record_rows, p => (p.status == Applied) implies (p.resulting_version >= 1 and p.result_note != "")),
    "A change that was applied says which version it made.",
  )
  val refused_has_reason: bool = rule(
    every(proposal_record_rows, p => (p.status == Refused) implies (p.result_note != "")),
    "A change that was refused says why.",
  )
}

module workspace_record {
  import temper.* from "./temper"

  type WorkspaceId = Id
  type Status = | Active
  type Row = {
    status: Status,
    title: str,
    p_online: User -> bool,
    p_name: User -> str,
    last_move_by: Option[User],
    last_move_summary: str,
    move_count: int,
  }
  type Msg = NoMsgs
  type Ask = NoAsks
  type OpenIn = { title: str, name: Option[str] }
  type JoinIn = { name: Option[str] }
  type PulseIn = { summary: str }

  pure val record: RecordDecl = { name: "Workspace", status: "status" }
  pure val moves: List[MoveDecl[Status]] = [
    { name: "open_workspace", from: FirstMove },
    { name: "join_room", from: Statuses([Active]) },
    { name: "leave_room", from: Statuses([Active]) },
    { name: "post_pulse", from: Statuses([Active]) },
  ]
  pure val marks: List[Mark] = [
    StatusSays({ status: "Active", says: "Open" }),
    MoveSays({ move: "open_workspace", says: "Open the room" }),
    MoveSays({ move: "join_room", says: "Come in" }),
    MoveSays({ move: "leave_room", says: "Leave" }),
    MoveSays({ move: "post_pulse", says: "Tell the room" }),
  ]

  pure val initial: Row = {
    status: Active,
    title: "Room",
    p_online: Map(),
    p_name: Map(),
    last_move_by: None,
    last_move_summary: "",
    move_count: 0,
  }

  // Whoever left stays in the list until the next person comes in, so that the room can show who has just gone and
  // still never grows past the people in it.
  pure def still_here(online: User -> bool): Set[User] = keys(online).filter(u => or_else(online.get(u), false))
  pure def name_is_short(name: Option[str]): bool = length(or_else(name, "")) <= 40

  pure def open_workspace_guard(i: OpenIn, c: Ctx): bool = and {
    require(i.title != "", "A room needs a title."),
    require(name_is_short(i.name), "A name has at most 40 characters."),
  }
  pure def open_workspace_apply(i: OpenIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      status: Active,
      title: i.title,
      p_online: Map(caller_user(c) -> true),
      p_name: Map(caller_user(c) -> or_else(i.name, "Guest")),
      last_move_by: None,
      last_move_summary: "",
      move_count: 0,
    },
    follow: [],
  }

  pure def join_room_guard(t: Row, i: JoinIn, c: Ctx): bool =
    require(name_is_short(i.name), "A name has at most 40 characters.")
  pure def join_room_apply(t: Row, i: JoinIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    val here = still_here(t.p_online)
    val known = or_else(t.p_name.get(caller_user(c)), "Guest")
    {
      next: {
        ...t,
        p_online: here.mapBy(u => true).put(caller_user(c), true),
        p_name: here.mapBy(u => or_else(t.p_name.get(u), "Guest")).put(caller_user(c), or_else(i.name, known)),
      },
      follow: [],
    }
  }

  pure def leave_room_guard(t: Row, i: NoInput, c: Ctx): bool =
    require(or_else(t.p_online.get(caller_user(c)), false), "You are not in this room.")
  pure def leave_room_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, p_online: t.p_online.put(caller_user(c), false) },
    follow: [],
  }

  pure def post_pulse_guard(t: Row, i: PulseIn, c: Ctx): bool = and {
    require(i.summary != "", "Say something."),
    require(length(i.summary) <= 280, "A message has at most 280 characters."),
  }
  pure def post_pulse_apply(t: Row, i: PulseIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, last_move_by: acting_for(c), last_move_summary: i.summary, move_count: t.move_count + 1 },
    follow: [],
  }

  val move_count_non_negative: bool = rule(
    every(workspace_record_rows, w => w.move_count >= 0),
    "The count of messages never drops below zero.",
  )
}

module unikon {
  import temper.* from "./temper"
  import catalog_record as catalog_record
  import proposal_record as proposal_record
  import workspace_record as workspace_record

  pure val roles: List[str] = ["owner"]
  pure val statements: List[Statement] = [
    // Whoever changes UniKon changes what everyone sees, so that is its owner's.
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppPropose), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppDeploy), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppGiveGrant), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppTakeGrant), when: Always },
    { decide: Permit, who: CallerPerson, what: MovesOf({ record: "CatalogEntry", moves: ["register", "evolve_entry", "archive", "restore"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: MovesOf({ record: "Proposal", moves: ["propose", "mark_applied", "mark_refused"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: MovesOf({ record: "Workspace", moves: ["open_workspace", "join_room", "leave_room", "post_pulse"] }), when: Always },
    { decide: Permit, who: CallerAgent, what: MovesOf({ record: "CatalogEntry", moves: ["register", "evolve_entry", "archive", "restore"] }), when: Always },
    { decide: Permit, who: CallerAgent, what: MovesOf({ record: "Proposal", moves: ["propose", "mark_applied", "mark_refused"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: ReadsOf({ record: "CatalogEntry", fields: AllFields }), when: Always },
    { decide: Permit, who: CallerPerson, what: ReadsOf({ record: "Proposal", fields: AllFields }), when: Always },
    { decide: Permit, who: CallerPerson, what: ReadsOf({ record: "Workspace", fields: AllFields }), when: Always },
    { decide: Permit, who: CallerAgent, what: ReadsOf({ record: "CatalogEntry", fields: AllFields }), when: Always },
    { decide: Permit, who: CallerAgent, what: ReadsOf({ record: "Proposal", fields: AllFields }), when: Always },
    { decide: Permit, who: CallerAnonymous, what: ReadsOf({ record: "CatalogEntry", fields: AllFields }), when: WhenHolds("is_public") },
  ]
}
