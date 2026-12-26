// Katagami's design commons as an automaton: what people make for the library, how a curator reviews it, and what
// the public may read of it. katagami.ai and UniKon's My Look are readers of this, and keep no copy of its rules.
//
// Ingredient, Recipe, MotionStyle, Character and Dress go through the same review:
//
//   Draft -> Submitted -> Approved -> Published <-> Unpublished
//                      -> Rejected
//
// An author's edit takes an item back to Draft and gives it a new version. An approval is of one version, so what is
// published is what a curator approved, to the letter. A published item can't be edited: it is unpublished first.
//
// A slug is for people to read. Nothing here can see that another item has the same one, so a reader that looks one up
// by its slug has to expect several, and a curator to notice. Submitting an item opens a Submission, which tells the item
// its id, and the decision closes it. The pending ones are the curators' queue for all kinds.
module submission_record {
  import temper.* from "./temper"

  type SubmissionId = Id
  type Status = Pending | Accepted | Declined | Withdrawn
  type Row = {
    status: Status,
    item_type: str,
    item: str,
    item_name: str,
    version: int,
    note: str,
    submitted_by: User,
    submitted_at: Time,
    decided_by: Option[User],
    decided_at: Option[Time],
    curator_note: str,
  }
  type Msg = NoMsgs
  type Ask = NoAsks
  type OpenIn = { item_type: str, item: str, item_name: str, version: int, note: str }
  type DeclineIn = { curator_note: str }

  pure val record: RecordDecl = { name: "Submission", status: "status" }
  pure val moves: List[MoveDecl[Status]] = [
    { name: "open", from: FirstMove },
    { name: "accept", from: Statuses([Pending]) },
    { name: "decline", from: Statuses([Pending]) },
    { name: "take_back", from: Statuses([Pending]) },
  ]
  pure val marks: List[Mark] = [
    Indexed("item"),
    Indexed("submitted_by"),
    Indexed("submitted_at"),
    StatusSays({ status: "Pending", says: "Waiting for a curator" }),
    StatusSays({ status: "Accepted", says: "Approved" }),
    StatusSays({ status: "Declined", says: "Declined" }),
    StatusSays({ status: "Withdrawn", says: "Taken back" }),
  ]
  pure def is_submitter(t: Row, c: Ctx): bool = Some(t.submitted_by) == acting_for(c)

  // What the items' own guards and rules share.
  pure def is_slug(slug: str): bool = length(slug) >= 1 and length(slug) <= 80
  pure def is_label(name: str): bool = length(name) >= 1 and length(name) <= 120

  pure def open_guard(i: OpenIn, c: Ctx): bool = and {
    require(by_message(c), "An item opens its own submission."),
    require(i.item != "" and i.version >= 1, "A submission is of one version of an item."),
  }
  pure def open_apply(i: OpenIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      status: Pending, item_type: i.item_type, item: i.item, item_name: i.item_name, version: i.version, note: i.note,
      submitted_by: caller_user(c), submitted_at: now(c), decided_by: None, decided_at: None, curator_note: "",
    },
    follow:
      if (i.item_type == "Ingredient") [SendToRecord({ to: sender(c), record: "Ingredient", msg: DoLink({ submission: own_id(c) }), paths: no_paths })]
      else if (i.item_type == "Recipe") [SendToRecord({ to: sender(c), record: "Recipe", msg: DoLink({ submission: own_id(c) }), paths: no_paths })]
      else if (i.item_type == "MotionStyle") [SendToRecord({ to: sender(c), record: "MotionStyle", msg: DoLink({ submission: own_id(c) }), paths: no_paths })]
      else if (i.item_type == "Character") [SendToRecord({ to: sender(c), record: "Character", msg: DoLink({ submission: own_id(c) }), paths: no_paths })]
      else if (i.item_type == "Dress") [SendToRecord({ to: sender(c), record: "Dress", msg: DoLink({ submission: own_id(c) }), paths: no_paths })]
      else [],
  }

  pure def accept_guard(t: Row, i: NoInput, c: Ctx): bool = require(by_message(c), "The item says how it was decided.")
  pure def accept_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Accepted, decided_by: Some(caller_user(c)), decided_at: Some(now(c)) },
    follow: [],
  }

  pure def decline_guard(t: Row, i: DeclineIn, c: Ctx): bool = and {
    require(by_message(c), "The item says how it was decided."),
    require(i.curator_note != "", "Say why it was declined."),
  }
  pure def decline_apply(t: Row, i: DeclineIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Declined, decided_by: Some(caller_user(c)), decided_at: Some(now(c)), curator_note: i.curator_note },
    follow: [],
  }

  pure def take_back_guard(t: Row, i: NoInput, c: Ctx): bool = require(by_message(c), "The item says that it was taken back.")
  pure def take_back_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Withdrawn, decided_at: Some(now(c)) },
    follow: [],
  }

  val submission_names_an_item: bool = rule(
    every(submission_record_rows, s => s.item != "" and s.version >= 1),
    "A submission says which version of which item it is of.",
  )
  val decision_has_a_curator: bool = rule(
    every(submission_record_rows, s => (s.status == Accepted or s.status == Declined) implies s.decided_by != None),
    "A decided submission says who decided it.",
  )
  val decline_has_a_reason: bool = rule(
    every(submission_record_rows, s => (s.status == Declined) implies s.curator_note != ""),
    "A declined submission says why.",
  )
  pure def decision_is_final(before: Row, after: Row): bool = step_rule(
    before.status == Pending,
    "A decided submission never changes.",
  )
}

// A style to make things with. `content` is what an agent works from: a language's DESIGN.md, a palette's roles, an art
// style's prompt template, a code art's code or a writing style's VOICE.md. `tokens` are design tokens in JSON.
module ingredient_record {
  import temper.* from "./temper"
  import submission_record as submission_record

  type IngredientId = Id
  type Status = Draft | Submitted | Approved | Rejected | Published | Unpublished
  type Row = {
    status: Status,
    slug: str,
    name: str,
    summary: str,
    tags: List[str],
    parents: List[str],
    credit: str,
    made_with: str,
    kind: str,
    content: str,
    tokens: str,
    picture: str,
    author: User,
    version: int,
    approved_version: int,
    approved_by: Option[User],
    curator_note: str,
    submissions: int,
    submission: Option[submission_record::SubmissionId],
    updated_at: Time,
  }
  type Msg = NoMsgs
  type Ask = NoAsks
  type CreateIn = {
    slug: str, name: str, summary: str, tags: List[str], parents: List[str], credit: str, made_with: str,
    kind: str, content: str, tokens: str, picture: str,
  }
  type EditIn = {
    slug: str, name: str, summary: str, tags: List[str], parents: List[str], credit: str, made_with: str,
    kind: str, content: str, tokens: str, picture: str,
  }
  type SubmitIn = { note: str }
  type LinkIn = { submission: submission_record::SubmissionId }
  type ReasonIn = { reason: str }

  pure val record: RecordDecl = { name: "Ingredient", status: "status" }
  pure val moves: List[MoveDecl[Status]] = [
    { name: "create", from: FirstMove },
    { name: "edit", from: Statuses([Draft, Approved, Rejected, Unpublished]) },
    { name: "submit", from: Statuses([Draft, Rejected]) },
    { name: "link", from: Statuses([Submitted]) },
    { name: "withdraw", from: Statuses([Submitted]) },
    { name: "approve", from: Statuses([Submitted]) },
    { name: "reject", from: Statuses([Submitted]) },
    { name: "publish", from: Statuses([Approved, Unpublished]) },
    { name: "unpublish", from: Statuses([Published]) },
  ]
  pure val marks: List[Mark] = [
    Indexed("kind"),
    Indexed("slug"),
    Indexed("author"),
    Indexed("updated_at"),
    StatusSays({ status: "Draft", says: "Saved, only yours" }),
    StatusSays({ status: "Submitted", says: "Waiting for a curator" }),
    StatusSays({ status: "Approved", says: "Approved, not out yet" }),
    StatusSays({ status: "Rejected", says: "Declined" }),
    StatusSays({ status: "Published", says: "In the library" }),
    StatusSays({ status: "Unpublished", says: "Taken out of the library" }),
  ]

  pure def is_published(t: Row, c: Ctx): bool = t.status == Published
  pure def is_author(t: Row, c: Ctx): bool = Some(t.author) == acting_for(c)

  // Text and not cases, since the solver isn't told of cases and a rule reads this.
  pure def is_kind(k: str): bool =
    k == "design_language" or k == "palette" or k == "art_style" or k == "code_art" or k == "writing_style"
  pure def needs_tokens(k: str): bool = k == "design_language" or k == "palette"

  pure def create_guard(i: CreateIn, c: Ctx): bool = and {
    require(submission_record::is_slug(i.slug), "A slug has 1 to 80 characters."),
    require(submission_record::is_label(i.name), "A name has 1 to 120 characters."),
    require(is_kind(i.kind), "An ingredient is a design_language, a palette, an art_style, a code_art or a writing_style."),
  }
  pure def create_apply(i: CreateIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      status: Draft, slug: i.slug, name: i.name, summary: i.summary, tags: i.tags, parents: i.parents,
      credit: i.credit, made_with: i.made_with, kind: i.kind, content: i.content, tokens: i.tokens, picture: i.picture,
      author: caller_user(c), version: 1, approved_version: 0, approved_by: None, curator_note: "", submissions: 0, submission: None,
      updated_at: now(c),
    },
    follow: [],
  }

  // The curator's last note stays with the draft, for its author to work from.
  pure def edit_guard(t: Row, i: EditIn, c: Ctx): bool = and {
    require(submission_record::is_slug(i.slug), "A slug has 1 to 80 characters."),
    require(submission_record::is_label(i.name), "A name has 1 to 120 characters."),
    require(is_kind(i.kind), "An ingredient is a design_language, a palette, an art_style, a code_art or a writing_style."),
  }
  pure def edit_apply(t: Row, i: EditIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      ...t, status: Draft, slug: i.slug, name: i.name, summary: i.summary, tags: i.tags, parents: i.parents,
      credit: i.credit, made_with: i.made_with, kind: i.kind, content: i.content, tokens: i.tokens, picture: i.picture,
      version: t.version + 1, approved_version: 0, approved_by: None, updated_at: now(c),
    },
    follow: [],
  }

  pure def submit_guard(t: Row, i: SubmitIn, c: Ctx): bool = and {
    require(t.content != "" and t.picture != "", "An ingredient needs its content and a picture."),
    require(needs_tokens(t.kind) implies t.tokens != "", "A design language and a palette need their tokens."),
  }
  pure def submit_apply(t: Row, i: SubmitIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Submitted, submissions: t.submissions + 1, submission: None, updated_at: now(c) },
    follow: [Make({
      record: "Submission", id: minted_id(c),
      msg: DoOpen({ item_type: "Ingredient", item: as_text(own_id(c)), item_name: t.name, version: t.version, note: i.note }), paths: no_paths,
    })],
  }

  // The submission that `submit` opened says which one it is.
  pure def link_guard(t: Row, i: LinkIn, c: Ctx): bool = require(by_message(c) and t.submission == None, "A submission links itself, once.")
  pure def link_apply(t: Row, i: LinkIn, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { ...t, submission: Some(i.submission) }, follow: [] }

  pure def withdraw_guard(t: Row, i: NoInput, c: Ctx): bool =
    require(t.submission != None, "Its submission is still being opened. Try again.")
  pure def withdraw_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Draft, updated_at: now(c) },
    follow: [SendToRecordIfAny({ to: t.submission, msg: DoTake_back(Nothing), paths: no_paths })],
  }

  pure def approve_guard(t: Row, i: NoInput, c: Ctx): bool =
    require(t.submission != None, "Its submission is still being opened. Try again.")
  pure def approve_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      ...t, status: Approved, approved_by: Some(caller_user(c)), approved_version: t.version, curator_note: "", updated_at: now(c),
    },
    follow: [SendToRecordIfAny({ to: t.submission, msg: DoAccept(Nothing), paths: no_paths })],
  }

  pure def reject_guard(t: Row, i: ReasonIn, c: Ctx): bool = and {
    require(t.submission != None, "Its submission is still being opened. Try again."),
    require(i.reason != "", "Tell the author why."),
  }
  pure def reject_apply(t: Row, i: ReasonIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Rejected, curator_note: i.reason, updated_at: now(c) },
    follow: [SendToRecordIfAny({ to: t.submission, msg: DoDecline({ curator_note: i.reason }), paths: no_paths })],
  }

  pure def publish_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def publish_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Published, curator_note: "", updated_at: now(c) },
    follow: [],
  }

  pure def unpublish_guard(t: Row, i: ReasonIn, c: Ctx): bool = require(i.reason != "", "Tell the author why.")
  pure def unpublish_apply(t: Row, i: ReasonIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Unpublished, curator_note: i.reason, updated_at: now(c) },
    follow: [],
  }

  val has_a_slug_and_a_name: bool = rule(
    every(ingredient_record_rows, t => submission_record::is_slug(t.slug) and submission_record::is_label(t.name)),
    "An ingredient always has a slug of 1 to 80 characters and a name.",
  )
  val is_of_a_known_kind: bool = rule(every(ingredient_record_rows, t => is_kind(t.kind)), "An ingredient is of one of the five kinds.")
  val is_whole: bool = rule(
    every(ingredient_record_rows, t => t.status == Draft or (t.content != "" and t.picture != "")),
    "An ingredient needs its content and a picture before a curator or the public sees it.",
  )
  val has_its_tokens: bool = rule(
    every(ingredient_record_rows, t => t.status == Draft or (needs_tokens(t.kind) implies t.tokens != "")),
    "A design language and a palette need their tokens before a curator or the public sees it.",
  )
  val published_is_what_was_approved: bool = rule(
    every(ingredient_record_rows, t =>
      (t.status == Approved or t.status == Published or t.status == Unpublished)
        implies (t.approved_by != None and t.approved_version == t.version)),
    "Nothing is approved or published but the very version that a curator approved.",
  )
  val refusal_has_a_reason: bool = rule(
    every(ingredient_record_rows, t => (t.status == Rejected or t.status == Unpublished) implies t.curator_note != ""),
    "An ingredient that was declined or taken out of the library says why.",
  )
  val submissions_are_counted: bool = rule(
    every(ingredient_record_rows, t => t.version >= 1 and t.submissions >= 0 and (t.status == Draft or t.submissions >= 1)),
    "Submissions never drop below zero, and nothing gets past Draft without one.",
  )
  pure def published_never_changes(before: Row, after: Row): bool = step_rule(
    (before.status == Published) implies (after.version == before.version and after.slug == before.slug and after.name == before.name and after.kind == before.kind and after.content == before.content and after.tokens == before.tokens and after.picture == before.picture),
    "What is published is never edited in place.",
  )
  pure def only_a_submission_is_approved(before: Row, after: Row): bool = step_rule(
    (after.status == Approved) implies (before.status == Submitted),
    "Only what was submitted can be approved.",
  )
  pure def author_stays(before: Row, after: Row): bool = step_rule(
    after.author == before.author and after.version >= before.version,
    "An ingredient keeps its author, and its versions only go up.",
  )
}

// A finished thing made with ingredients, and how to make one like it. `ingredients` is a JSON list of
// { type, slug, role }, and `method` is the RECIPE.md that an agent follows.
module recipe_record {
  import temper.* from "./temper"
  import submission_record as submission_record

  type RecipeId = Id
  type Status = Draft | Submitted | Approved | Rejected | Published | Unpublished
  type Row = {
    status: Status,
    slug: str,
    name: str,
    summary: str,
    tags: List[str],
    parents: List[str],
    credit: str,
    made_with: str,
    dish_url: str,
    ingredients: str,
    method: str,
    picture: str,
    author: User,
    version: int,
    approved_version: int,
    approved_by: Option[User],
    curator_note: str,
    submissions: int,
    submission: Option[submission_record::SubmissionId],
    updated_at: Time,
  }
  type Msg = NoMsgs
  type Ask = NoAsks
  type CreateIn = {
    slug: str, name: str, summary: str, tags: List[str], parents: List[str], credit: str, made_with: str,
    dish_url: str, ingredients: str, method: str, picture: str,
  }
  type EditIn = {
    slug: str, name: str, summary: str, tags: List[str], parents: List[str], credit: str, made_with: str,
    dish_url: str, ingredients: str, method: str, picture: str,
  }
  type SubmitIn = { note: str }
  type LinkIn = { submission: submission_record::SubmissionId }
  type ReasonIn = { reason: str }

  pure val record: RecordDecl = { name: "Recipe", status: "status" }
  pure val moves: List[MoveDecl[Status]] = [
    { name: "create", from: FirstMove },
    { name: "edit", from: Statuses([Draft, Approved, Rejected, Unpublished]) },
    { name: "submit", from: Statuses([Draft, Rejected]) },
    { name: "link", from: Statuses([Submitted]) },
    { name: "withdraw", from: Statuses([Submitted]) },
    { name: "approve", from: Statuses([Submitted]) },
    { name: "reject", from: Statuses([Submitted]) },
    { name: "publish", from: Statuses([Approved, Unpublished]) },
    { name: "unpublish", from: Statuses([Published]) },
  ]
  pure val marks: List[Mark] = [
    Indexed("slug"),
    Indexed("author"),
    Indexed("updated_at"),
    StatusSays({ status: "Draft", says: "Saved, only yours" }),
    StatusSays({ status: "Submitted", says: "Waiting for a curator" }),
    StatusSays({ status: "Approved", says: "Approved, not out yet" }),
    StatusSays({ status: "Rejected", says: "Declined" }),
    StatusSays({ status: "Published", says: "In the library" }),
    StatusSays({ status: "Unpublished", says: "Taken out of the library" }),
  ]

  pure def is_published(t: Row, c: Ctx): bool = t.status == Published
  pure def is_author(t: Row, c: Ctx): bool = Some(t.author) == acting_for(c)

  pure def create_guard(i: CreateIn, c: Ctx): bool = and {
    require(submission_record::is_slug(i.slug), "A slug has 1 to 80 characters."),
    require(submission_record::is_label(i.name), "A name has 1 to 120 characters."),
  }
  pure def create_apply(i: CreateIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      status: Draft, slug: i.slug, name: i.name, summary: i.summary, tags: i.tags, parents: i.parents,
      credit: i.credit, made_with: i.made_with, dish_url: i.dish_url, ingredients: i.ingredients, method: i.method, picture: i.picture,
      author: caller_user(c), version: 1, approved_version: 0, approved_by: None, curator_note: "", submissions: 0, submission: None,
      updated_at: now(c),
    },
    follow: [],
  }

  // The curator's last note stays with the draft, for its author to work from.
  pure def edit_guard(t: Row, i: EditIn, c: Ctx): bool = and {
    require(submission_record::is_slug(i.slug), "A slug has 1 to 80 characters."),
    require(submission_record::is_label(i.name), "A name has 1 to 120 characters."),
  }
  pure def edit_apply(t: Row, i: EditIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      ...t, status: Draft, slug: i.slug, name: i.name, summary: i.summary, tags: i.tags, parents: i.parents,
      credit: i.credit, made_with: i.made_with, dish_url: i.dish_url, ingredients: i.ingredients, method: i.method, picture: i.picture,
      version: t.version + 1, approved_version: 0, approved_by: None, updated_at: now(c),
    },
    follow: [],
  }

  pure def submit_guard(t: Row, i: SubmitIn, c: Ctx): bool =
    require(t.dish_url != "" and t.ingredients != "" and t.method != "" and t.picture != "", "A recipe needs its dish, its ingredients, its method and a picture.")
  pure def submit_apply(t: Row, i: SubmitIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Submitted, submissions: t.submissions + 1, submission: None, updated_at: now(c) },
    follow: [Make({
      record: "Submission", id: minted_id(c),
      msg: DoOpen({ item_type: "Recipe", item: as_text(own_id(c)), item_name: t.name, version: t.version, note: i.note }), paths: no_paths,
    })],
  }

  // The submission that `submit` opened says which one it is.
  pure def link_guard(t: Row, i: LinkIn, c: Ctx): bool = require(by_message(c) and t.submission == None, "A submission links itself, once.")
  pure def link_apply(t: Row, i: LinkIn, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { ...t, submission: Some(i.submission) }, follow: [] }

  pure def withdraw_guard(t: Row, i: NoInput, c: Ctx): bool =
    require(t.submission != None, "Its submission is still being opened. Try again.")
  pure def withdraw_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Draft, updated_at: now(c) },
    follow: [SendToRecordIfAny({ to: t.submission, msg: DoTake_back(Nothing), paths: no_paths })],
  }

  pure def approve_guard(t: Row, i: NoInput, c: Ctx): bool =
    require(t.submission != None, "Its submission is still being opened. Try again.")
  pure def approve_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      ...t, status: Approved, approved_by: Some(caller_user(c)), approved_version: t.version, curator_note: "", updated_at: now(c),
    },
    follow: [SendToRecordIfAny({ to: t.submission, msg: DoAccept(Nothing), paths: no_paths })],
  }

  pure def reject_guard(t: Row, i: ReasonIn, c: Ctx): bool = and {
    require(t.submission != None, "Its submission is still being opened. Try again."),
    require(i.reason != "", "Tell the author why."),
  }
  pure def reject_apply(t: Row, i: ReasonIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Rejected, curator_note: i.reason, updated_at: now(c) },
    follow: [SendToRecordIfAny({ to: t.submission, msg: DoDecline({ curator_note: i.reason }), paths: no_paths })],
  }

  pure def publish_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def publish_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Published, curator_note: "", updated_at: now(c) },
    follow: [],
  }

  pure def unpublish_guard(t: Row, i: ReasonIn, c: Ctx): bool = require(i.reason != "", "Tell the author why.")
  pure def unpublish_apply(t: Row, i: ReasonIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Unpublished, curator_note: i.reason, updated_at: now(c) },
    follow: [],
  }

  val has_a_slug_and_a_name: bool = rule(
    every(recipe_record_rows, t => submission_record::is_slug(t.slug) and submission_record::is_label(t.name)),
    "A recipe always has a slug of 1 to 80 characters and a name.",
  )
  val is_whole: bool = rule(
    every(recipe_record_rows, t => t.status == Draft or (t.dish_url != "" and t.ingredients != "" and t.method != "" and t.picture != "")),
    "A recipe needs its dish, its ingredients, its method and a picture before a curator or the public sees it.",
  )
  val published_is_what_was_approved: bool = rule(
    every(recipe_record_rows, t =>
      (t.status == Approved or t.status == Published or t.status == Unpublished)
        implies (t.approved_by != None and t.approved_version == t.version)),
    "Nothing is approved or published but the very version that a curator approved.",
  )
  val refusal_has_a_reason: bool = rule(
    every(recipe_record_rows, t => (t.status == Rejected or t.status == Unpublished) implies t.curator_note != ""),
    "A recipe that was declined or taken out of the library says why.",
  )
  val submissions_are_counted: bool = rule(
    every(recipe_record_rows, t => t.version >= 1 and t.submissions >= 0 and (t.status == Draft or t.submissions >= 1)),
    "Submissions never drop below zero, and nothing gets past Draft without one.",
  )
  pure def published_never_changes(before: Row, after: Row): bool = step_rule(
    (before.status == Published) implies (after.version == before.version and after.slug == before.slug and after.name == before.name and after.dish_url == before.dish_url and after.ingredients == before.ingredients and after.method == before.method and after.picture == before.picture),
    "What is published is never edited in place.",
  )
  pure def only_a_submission_is_approved(before: Row, after: Row): bool = step_rule(
    (after.status == Approved) implies (before.status == Submitted),
    "Only what was submitted can be approved.",
  )
  pure def author_stays(before: Row, after: Row): bool = step_rule(
    after.author == before.author and after.version >= before.version,
    "A recipe keeps its author, and its versions only go up.",
  )
}

// How a short video looks in time. `style` is the whole style as JSON, and `sample` the short film that was made by
// following it.
module motion_style_record {
  import temper.* from "./temper"
  import submission_record as submission_record

  type MotionStyleId = Id
  type Status = Draft | Submitted | Approved | Rejected | Published | Unpublished
  type Row = {
    status: Status,
    slug: str,
    name: str,
    summary: str,
    tags: List[str],
    parents: List[str],
    credit: str,
    made_with: str,
    style: str,
    sample: str,
    picture: str,
    author: User,
    version: int,
    approved_version: int,
    approved_by: Option[User],
    curator_note: str,
    submissions: int,
    submission: Option[submission_record::SubmissionId],
    updated_at: Time,
  }
  type Msg = NoMsgs
  type Ask = NoAsks
  type CreateIn = {
    slug: str, name: str, summary: str, tags: List[str], parents: List[str], credit: str, made_with: str,
    style: str, sample: str, picture: str,
  }
  type EditIn = {
    slug: str, name: str, summary: str, tags: List[str], parents: List[str], credit: str, made_with: str,
    style: str, sample: str, picture: str,
  }
  type SubmitIn = { note: str }
  type LinkIn = { submission: submission_record::SubmissionId }
  type ReasonIn = { reason: str }

  pure val record: RecordDecl = { name: "MotionStyle", status: "status" }
  pure val moves: List[MoveDecl[Status]] = [
    { name: "create", from: FirstMove },
    { name: "edit", from: Statuses([Draft, Approved, Rejected, Unpublished]) },
    { name: "submit", from: Statuses([Draft, Rejected]) },
    { name: "link", from: Statuses([Submitted]) },
    { name: "withdraw", from: Statuses([Submitted]) },
    { name: "approve", from: Statuses([Submitted]) },
    { name: "reject", from: Statuses([Submitted]) },
    { name: "publish", from: Statuses([Approved, Unpublished]) },
    { name: "unpublish", from: Statuses([Published]) },
  ]
  pure val marks: List[Mark] = [
    Indexed("slug"),
    Indexed("author"),
    Indexed("updated_at"),
    StatusSays({ status: "Draft", says: "Saved, only yours" }),
    StatusSays({ status: "Submitted", says: "Waiting for a curator" }),
    StatusSays({ status: "Approved", says: "Approved, not out yet" }),
    StatusSays({ status: "Rejected", says: "Declined" }),
    StatusSays({ status: "Published", says: "In the library" }),
    StatusSays({ status: "Unpublished", says: "Taken out of the library" }),
  ]

  pure def is_published(t: Row, c: Ctx): bool = t.status == Published
  pure def is_author(t: Row, c: Ctx): bool = Some(t.author) == acting_for(c)

  pure def create_guard(i: CreateIn, c: Ctx): bool = and {
    require(submission_record::is_slug(i.slug), "A slug has 1 to 80 characters."),
    require(submission_record::is_label(i.name), "A name has 1 to 120 characters."),
  }
  pure def create_apply(i: CreateIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      status: Draft, slug: i.slug, name: i.name, summary: i.summary, tags: i.tags, parents: i.parents,
      credit: i.credit, made_with: i.made_with, style: i.style, sample: i.sample, picture: i.picture,
      author: caller_user(c), version: 1, approved_version: 0, approved_by: None, curator_note: "", submissions: 0, submission: None,
      updated_at: now(c),
    },
    follow: [],
  }

  // The curator's last note stays with the draft, for its author to work from.
  pure def edit_guard(t: Row, i: EditIn, c: Ctx): bool = and {
    require(submission_record::is_slug(i.slug), "A slug has 1 to 80 characters."),
    require(submission_record::is_label(i.name), "A name has 1 to 120 characters."),
  }
  pure def edit_apply(t: Row, i: EditIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      ...t, status: Draft, slug: i.slug, name: i.name, summary: i.summary, tags: i.tags, parents: i.parents,
      credit: i.credit, made_with: i.made_with, style: i.style, sample: i.sample, picture: i.picture,
      version: t.version + 1, approved_version: 0, approved_by: None, updated_at: now(c),
    },
    follow: [],
  }

  pure def submit_guard(t: Row, i: SubmitIn, c: Ctx): bool =
    require(t.style != "" and t.sample != "" and t.picture != "", "A motion style needs its style, a sample film and a picture.")
  pure def submit_apply(t: Row, i: SubmitIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Submitted, submissions: t.submissions + 1, submission: None, updated_at: now(c) },
    follow: [Make({
      record: "Submission", id: minted_id(c),
      msg: DoOpen({ item_type: "MotionStyle", item: as_text(own_id(c)), item_name: t.name, version: t.version, note: i.note }), paths: no_paths,
    })],
  }

  // The submission that `submit` opened says which one it is.
  pure def link_guard(t: Row, i: LinkIn, c: Ctx): bool = require(by_message(c) and t.submission == None, "A submission links itself, once.")
  pure def link_apply(t: Row, i: LinkIn, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { ...t, submission: Some(i.submission) }, follow: [] }

  pure def withdraw_guard(t: Row, i: NoInput, c: Ctx): bool =
    require(t.submission != None, "Its submission is still being opened. Try again.")
  pure def withdraw_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Draft, updated_at: now(c) },
    follow: [SendToRecordIfAny({ to: t.submission, msg: DoTake_back(Nothing), paths: no_paths })],
  }

  pure def approve_guard(t: Row, i: NoInput, c: Ctx): bool =
    require(t.submission != None, "Its submission is still being opened. Try again.")
  pure def approve_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      ...t, status: Approved, approved_by: Some(caller_user(c)), approved_version: t.version, curator_note: "", updated_at: now(c),
    },
    follow: [SendToRecordIfAny({ to: t.submission, msg: DoAccept(Nothing), paths: no_paths })],
  }

  pure def reject_guard(t: Row, i: ReasonIn, c: Ctx): bool = and {
    require(t.submission != None, "Its submission is still being opened. Try again."),
    require(i.reason != "", "Tell the author why."),
  }
  pure def reject_apply(t: Row, i: ReasonIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Rejected, curator_note: i.reason, updated_at: now(c) },
    follow: [SendToRecordIfAny({ to: t.submission, msg: DoDecline({ curator_note: i.reason }), paths: no_paths })],
  }

  pure def publish_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def publish_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Published, curator_note: "", updated_at: now(c) },
    follow: [],
  }

  pure def unpublish_guard(t: Row, i: ReasonIn, c: Ctx): bool = require(i.reason != "", "Tell the author why.")
  pure def unpublish_apply(t: Row, i: ReasonIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Unpublished, curator_note: i.reason, updated_at: now(c) },
    follow: [],
  }

  val has_a_slug_and_a_name: bool = rule(
    every(motion_style_record_rows, t => submission_record::is_slug(t.slug) and submission_record::is_label(t.name)),
    "A motion style always has a slug of 1 to 80 characters and a name.",
  )
  val is_whole: bool = rule(
    every(motion_style_record_rows, t => t.status == Draft or (t.style != "" and t.sample != "" and t.picture != "")),
    "A motion style needs its style, a sample film and a picture before a curator or the public sees it.",
  )
  val published_is_what_was_approved: bool = rule(
    every(motion_style_record_rows, t =>
      (t.status == Approved or t.status == Published or t.status == Unpublished)
        implies (t.approved_by != None and t.approved_version == t.version)),
    "Nothing is approved or published but the very version that a curator approved.",
  )
  val refusal_has_a_reason: bool = rule(
    every(motion_style_record_rows, t => (t.status == Rejected or t.status == Unpublished) implies t.curator_note != ""),
    "A motion style that was declined or taken out of the library says why.",
  )
  val submissions_are_counted: bool = rule(
    every(motion_style_record_rows, t => t.version >= 1 and t.submissions >= 0 and (t.status == Draft or t.submissions >= 1)),
    "Submissions never drop below zero, and nothing gets past Draft without one.",
  )
  pure def published_never_changes(before: Row, after: Row): bool = step_rule(
    (before.status == Published) implies (after.version == before.version and after.slug == before.slug and after.name == before.name and after.style == before.style and after.sample == before.sample and after.picture == before.picture),
    "What is published is never edited in place.",
  )
  pure def only_a_submission_is_approved(before: Row, after: Row): bool = step_rule(
    (after.status == Approved) implies (before.status == Submitted),
    "Only what was submitted can be approved.",
  )
  pure def author_stays(before: Row, after: Row): bool = step_rule(
    after.author == before.author and after.version >= before.version,
    "A motion style keeps its author, and its versions only go up.",
  )
}

// Someone who stays the same from scene to scene. `profile` is who they are as JSON, and `media` their reference sheets.
module character_record {
  import temper.* from "./temper"
  import submission_record as submission_record

  type CharacterId = Id
  type Status = Draft | Submitted | Approved | Rejected | Published | Unpublished
  type Row = {
    status: Status,
    slug: str,
    name: str,
    summary: str,
    tags: List[str],
    parents: List[str],
    credit: str,
    made_with: str,
    profile: str,
    media: str,
    picture: str,
    author: User,
    version: int,
    approved_version: int,
    approved_by: Option[User],
    curator_note: str,
    submissions: int,
    submission: Option[submission_record::SubmissionId],
    updated_at: Time,
  }
  type Msg = NoMsgs
  type Ask = NoAsks
  type CreateIn = {
    slug: str, name: str, summary: str, tags: List[str], parents: List[str], credit: str, made_with: str,
    profile: str, media: str, picture: str,
  }
  type EditIn = {
    slug: str, name: str, summary: str, tags: List[str], parents: List[str], credit: str, made_with: str,
    profile: str, media: str, picture: str,
  }
  type SubmitIn = { note: str }
  type LinkIn = { submission: submission_record::SubmissionId }
  type ReasonIn = { reason: str }

  pure val record: RecordDecl = { name: "Character", status: "status" }
  pure val moves: List[MoveDecl[Status]] = [
    { name: "create", from: FirstMove },
    { name: "edit", from: Statuses([Draft, Approved, Rejected, Unpublished]) },
    { name: "submit", from: Statuses([Draft, Rejected]) },
    { name: "link", from: Statuses([Submitted]) },
    { name: "withdraw", from: Statuses([Submitted]) },
    { name: "approve", from: Statuses([Submitted]) },
    { name: "reject", from: Statuses([Submitted]) },
    { name: "publish", from: Statuses([Approved, Unpublished]) },
    { name: "unpublish", from: Statuses([Published]) },
  ]
  pure val marks: List[Mark] = [
    Indexed("slug"),
    Indexed("author"),
    Indexed("updated_at"),
    StatusSays({ status: "Draft", says: "Saved, only yours" }),
    StatusSays({ status: "Submitted", says: "Waiting for a curator" }),
    StatusSays({ status: "Approved", says: "Approved, not out yet" }),
    StatusSays({ status: "Rejected", says: "Declined" }),
    StatusSays({ status: "Published", says: "In the library" }),
    StatusSays({ status: "Unpublished", says: "Taken out of the library" }),
  ]

  pure def is_published(t: Row, c: Ctx): bool = t.status == Published
  pure def is_author(t: Row, c: Ctx): bool = Some(t.author) == acting_for(c)

  pure def create_guard(i: CreateIn, c: Ctx): bool = and {
    require(submission_record::is_slug(i.slug), "A slug has 1 to 80 characters."),
    require(submission_record::is_label(i.name), "A name has 1 to 120 characters."),
  }
  pure def create_apply(i: CreateIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      status: Draft, slug: i.slug, name: i.name, summary: i.summary, tags: i.tags, parents: i.parents,
      credit: i.credit, made_with: i.made_with, profile: i.profile, media: i.media, picture: i.picture,
      author: caller_user(c), version: 1, approved_version: 0, approved_by: None, curator_note: "", submissions: 0, submission: None,
      updated_at: now(c),
    },
    follow: [],
  }

  // The curator's last note stays with the draft, for its author to work from.
  pure def edit_guard(t: Row, i: EditIn, c: Ctx): bool = and {
    require(submission_record::is_slug(i.slug), "A slug has 1 to 80 characters."),
    require(submission_record::is_label(i.name), "A name has 1 to 120 characters."),
  }
  pure def edit_apply(t: Row, i: EditIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      ...t, status: Draft, slug: i.slug, name: i.name, summary: i.summary, tags: i.tags, parents: i.parents,
      credit: i.credit, made_with: i.made_with, profile: i.profile, media: i.media, picture: i.picture,
      version: t.version + 1, approved_version: 0, approved_by: None, updated_at: now(c),
    },
    follow: [],
  }

  pure def submit_guard(t: Row, i: SubmitIn, c: Ctx): bool =
    require(t.profile != "" and t.media != "" and t.picture != "", "A character needs a profile, reference media and a picture.")
  pure def submit_apply(t: Row, i: SubmitIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Submitted, submissions: t.submissions + 1, submission: None, updated_at: now(c) },
    follow: [Make({
      record: "Submission", id: minted_id(c),
      msg: DoOpen({ item_type: "Character", item: as_text(own_id(c)), item_name: t.name, version: t.version, note: i.note }), paths: no_paths,
    })],
  }

  // The submission that `submit` opened says which one it is.
  pure def link_guard(t: Row, i: LinkIn, c: Ctx): bool = require(by_message(c) and t.submission == None, "A submission links itself, once.")
  pure def link_apply(t: Row, i: LinkIn, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { ...t, submission: Some(i.submission) }, follow: [] }

  pure def withdraw_guard(t: Row, i: NoInput, c: Ctx): bool =
    require(t.submission != None, "Its submission is still being opened. Try again.")
  pure def withdraw_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Draft, updated_at: now(c) },
    follow: [SendToRecordIfAny({ to: t.submission, msg: DoTake_back(Nothing), paths: no_paths })],
  }

  pure def approve_guard(t: Row, i: NoInput, c: Ctx): bool =
    require(t.submission != None, "Its submission is still being opened. Try again.")
  pure def approve_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      ...t, status: Approved, approved_by: Some(caller_user(c)), approved_version: t.version, curator_note: "", updated_at: now(c),
    },
    follow: [SendToRecordIfAny({ to: t.submission, msg: DoAccept(Nothing), paths: no_paths })],
  }

  pure def reject_guard(t: Row, i: ReasonIn, c: Ctx): bool = and {
    require(t.submission != None, "Its submission is still being opened. Try again."),
    require(i.reason != "", "Tell the author why."),
  }
  pure def reject_apply(t: Row, i: ReasonIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Rejected, curator_note: i.reason, updated_at: now(c) },
    follow: [SendToRecordIfAny({ to: t.submission, msg: DoDecline({ curator_note: i.reason }), paths: no_paths })],
  }

  pure def publish_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def publish_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Published, curator_note: "", updated_at: now(c) },
    follow: [],
  }

  pure def unpublish_guard(t: Row, i: ReasonIn, c: Ctx): bool = require(i.reason != "", "Tell the author why.")
  pure def unpublish_apply(t: Row, i: ReasonIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Unpublished, curator_note: i.reason, updated_at: now(c) },
    follow: [],
  }

  val has_a_slug_and_a_name: bool = rule(
    every(character_record_rows, t => submission_record::is_slug(t.slug) and submission_record::is_label(t.name)),
    "A character always has a slug of 1 to 80 characters and a name.",
  )
  val is_whole: bool = rule(
    every(character_record_rows, t => t.status == Draft or (t.profile != "" and t.media != "" and t.picture != "")),
    "A character needs a profile, reference media and a picture before a curator or the public sees it.",
  )
  val published_is_what_was_approved: bool = rule(
    every(character_record_rows, t =>
      (t.status == Approved or t.status == Published or t.status == Unpublished)
        implies (t.approved_by != None and t.approved_version == t.version)),
    "Nothing is approved or published but the very version that a curator approved.",
  )
  val refusal_has_a_reason: bool = rule(
    every(character_record_rows, t => (t.status == Rejected or t.status == Unpublished) implies t.curator_note != ""),
    "A character that was declined or taken out of the library says why.",
  )
  val submissions_are_counted: bool = rule(
    every(character_record_rows, t => t.version >= 1 and t.submissions >= 0 and (t.status == Draft or t.submissions >= 1)),
    "Submissions never drop below zero, and nothing gets past Draft without one.",
  )
  pure def published_never_changes(before: Row, after: Row): bool = step_rule(
    (before.status == Published) implies (after.version == before.version and after.slug == before.slug and after.name == before.name and after.profile == before.profile and after.media == before.media and after.picture == before.picture),
    "What is published is never edited in place.",
  )
  pure def only_a_submission_is_approved(before: Row, after: Row): bool = step_rule(
    (after.status == Approved) implies (before.status == Submitted),
    "Only what was submitted can be approved.",
  )
  pure def author_stays(before: Row, after: Row): bool = step_rule(
    after.author == before.author and after.version >= before.version,
    "A character keeps its author, and its versions only go up.",
  )
}

// A design language's stylesheet for apps, which My Look puts on any app. `language` is the slug of its ingredient, and
// `kit_version` the app kit whose hooks it styles.
module dress_record {
  import temper.* from "./temper"
  import submission_record as submission_record

  type DressId = Id
  type Status = Draft | Submitted | Approved | Rejected | Published | Unpublished
  type Row = {
    status: Status,
    slug: str,
    name: str,
    summary: str,
    tags: List[str],
    parents: List[str],
    credit: str,
    made_with: str,
    language: str,
    css: str,
    kit_version: int,
    author: User,
    version: int,
    approved_version: int,
    approved_by: Option[User],
    curator_note: str,
    submissions: int,
    submission: Option[submission_record::SubmissionId],
    updated_at: Time,
  }
  type Msg = NoMsgs
  type Ask = NoAsks
  type CreateIn = {
    slug: str, name: str, summary: str, tags: List[str], parents: List[str], credit: str, made_with: str,
    language: str, css: str, kit_version: int,
  }
  type EditIn = {
    slug: str, name: str, summary: str, tags: List[str], parents: List[str], credit: str, made_with: str,
    language: str, css: str, kit_version: int,
  }
  type SubmitIn = { note: str }
  type LinkIn = { submission: submission_record::SubmissionId }
  type ReasonIn = { reason: str }

  pure val record: RecordDecl = { name: "Dress", status: "status" }
  pure val moves: List[MoveDecl[Status]] = [
    { name: "create", from: FirstMove },
    { name: "edit", from: Statuses([Draft, Approved, Rejected, Unpublished]) },
    { name: "submit", from: Statuses([Draft, Rejected]) },
    { name: "link", from: Statuses([Submitted]) },
    { name: "withdraw", from: Statuses([Submitted]) },
    { name: "approve", from: Statuses([Submitted]) },
    { name: "reject", from: Statuses([Submitted]) },
    { name: "publish", from: Statuses([Approved, Unpublished]) },
    { name: "unpublish", from: Statuses([Published]) },
  ]
  pure val marks: List[Mark] = [
    Indexed("language"),
    Indexed("slug"),
    Indexed("author"),
    Indexed("updated_at"),
    StatusSays({ status: "Draft", says: "Saved, only yours" }),
    StatusSays({ status: "Submitted", says: "Waiting for a curator" }),
    StatusSays({ status: "Approved", says: "Approved, not out yet" }),
    StatusSays({ status: "Rejected", says: "Declined" }),
    StatusSays({ status: "Published", says: "In the library" }),
    StatusSays({ status: "Unpublished", says: "Taken out of the library" }),
  ]

  pure def is_published(t: Row, c: Ctx): bool = t.status == Published
  pure def is_author(t: Row, c: Ctx): bool = Some(t.author) == acting_for(c)

  // The most that UniKon's app kit takes.
  pure val MAX_CSS: int = 120000

  pure def create_guard(i: CreateIn, c: Ctx): bool = and {
    require(submission_record::is_slug(i.slug), "A slug has 1 to 80 characters."),
    require(submission_record::is_label(i.name), "A name has 1 to 120 characters."),
    require(length(i.css) <= MAX_CSS, "A dress has at most 120,000 characters."),
  }
  pure def create_apply(i: CreateIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      status: Draft, slug: i.slug, name: i.name, summary: i.summary, tags: i.tags, parents: i.parents,
      credit: i.credit, made_with: i.made_with, language: i.language, css: i.css, kit_version: i.kit_version,
      author: caller_user(c), version: 1, approved_version: 0, approved_by: None, curator_note: "", submissions: 0, submission: None,
      updated_at: now(c),
    },
    follow: [],
  }

  // The curator's last note stays with the draft, for its author to work from.
  pure def edit_guard(t: Row, i: EditIn, c: Ctx): bool = and {
    require(submission_record::is_slug(i.slug), "A slug has 1 to 80 characters."),
    require(submission_record::is_label(i.name), "A name has 1 to 120 characters."),
    require(length(i.css) <= MAX_CSS, "A dress has at most 120,000 characters."),
  }
  pure def edit_apply(t: Row, i: EditIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      ...t, status: Draft, slug: i.slug, name: i.name, summary: i.summary, tags: i.tags, parents: i.parents,
      credit: i.credit, made_with: i.made_with, language: i.language, css: i.css, kit_version: i.kit_version,
      version: t.version + 1, approved_version: 0, approved_by: None, updated_at: now(c),
    },
    follow: [],
  }

  pure def submit_guard(t: Row, i: SubmitIn, c: Ctx): bool =
    require(t.language != "" and t.css != "" and t.kit_version >= 1, "A dress needs its language, its CSS and the version of the app kit it is for.")
  pure def submit_apply(t: Row, i: SubmitIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Submitted, submissions: t.submissions + 1, submission: None, updated_at: now(c) },
    follow: [Make({
      record: "Submission", id: minted_id(c),
      msg: DoOpen({ item_type: "Dress", item: as_text(own_id(c)), item_name: t.name, version: t.version, note: i.note }), paths: no_paths,
    })],
  }

  // The submission that `submit` opened says which one it is.
  pure def link_guard(t: Row, i: LinkIn, c: Ctx): bool = require(by_message(c) and t.submission == None, "A submission links itself, once.")
  pure def link_apply(t: Row, i: LinkIn, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { ...t, submission: Some(i.submission) }, follow: [] }

  pure def withdraw_guard(t: Row, i: NoInput, c: Ctx): bool =
    require(t.submission != None, "Its submission is still being opened. Try again.")
  pure def withdraw_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Draft, updated_at: now(c) },
    follow: [SendToRecordIfAny({ to: t.submission, msg: DoTake_back(Nothing), paths: no_paths })],
  }

  pure def approve_guard(t: Row, i: NoInput, c: Ctx): bool =
    require(t.submission != None, "Its submission is still being opened. Try again.")
  pure def approve_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      ...t, status: Approved, approved_by: Some(caller_user(c)), approved_version: t.version, curator_note: "", updated_at: now(c),
    },
    follow: [SendToRecordIfAny({ to: t.submission, msg: DoAccept(Nothing), paths: no_paths })],
  }

  pure def reject_guard(t: Row, i: ReasonIn, c: Ctx): bool = and {
    require(t.submission != None, "Its submission is still being opened. Try again."),
    require(i.reason != "", "Tell the author why."),
  }
  pure def reject_apply(t: Row, i: ReasonIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Rejected, curator_note: i.reason, updated_at: now(c) },
    follow: [SendToRecordIfAny({ to: t.submission, msg: DoDecline({ curator_note: i.reason }), paths: no_paths })],
  }

  pure def publish_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def publish_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Published, curator_note: "", updated_at: now(c) },
    follow: [],
  }

  pure def unpublish_guard(t: Row, i: ReasonIn, c: Ctx): bool = require(i.reason != "", "Tell the author why.")
  pure def unpublish_apply(t: Row, i: ReasonIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Unpublished, curator_note: i.reason, updated_at: now(c) },
    follow: [],
  }

  val has_a_slug_and_a_name: bool = rule(
    every(dress_record_rows, t => submission_record::is_slug(t.slug) and submission_record::is_label(t.name)),
    "A dress always has a slug of 1 to 80 characters and a name.",
  )
  val fits_the_app_kit: bool = rule(every(dress_record_rows, t => length(t.css) <= MAX_CSS), "A dress is never larger than the app kit takes.")
  val is_whole: bool = rule(
    every(dress_record_rows, t => t.status == Draft or (t.language != "" and t.css != "" and t.kit_version >= 1)),
    "A dress needs its language, its CSS and the version of the app kit it is for before a curator or the public sees it.",
  )
  val published_is_what_was_approved: bool = rule(
    every(dress_record_rows, t =>
      (t.status == Approved or t.status == Published or t.status == Unpublished)
        implies (t.approved_by != None and t.approved_version == t.version)),
    "Nothing is approved or published but the very version that a curator approved.",
  )
  val refusal_has_a_reason: bool = rule(
    every(dress_record_rows, t => (t.status == Rejected or t.status == Unpublished) implies t.curator_note != ""),
    "A dress that was declined or taken out of the library says why.",
  )
  val submissions_are_counted: bool = rule(
    every(dress_record_rows, t => t.version >= 1 and t.submissions >= 0 and (t.status == Draft or t.submissions >= 1)),
    "Submissions never drop below zero, and nothing gets past Draft without one.",
  )
  pure def published_never_changes(before: Row, after: Row): bool = step_rule(
    (before.status == Published) implies (after.version == before.version and after.slug == before.slug and after.name == before.name and after.language == before.language and after.css == before.css and after.kit_version == before.kit_version),
    "What is published is never edited in place.",
  )
  pure def only_a_submission_is_approved(before: Row, after: Row): bool = step_rule(
    (after.status == Approved) implies (before.status == Submitted),
    "Only what was submitted can be approved.",
  )
  pure def author_stays(before: Row, after: Row): bool = step_rule(
    after.author == before.author and after.version >= before.version,
    "A dress keeps its author, and its versions only go up.",
  )
}

module katagami {
  import temper.* from "./temper"
  import submission_record as submission_record
  import ingredient_record as ingredient_record
  import recipe_record as recipe_record
  import motion_style_record as motion_style_record
  import character_record as character_record
  import dress_record as dress_record

  pure val summary: str = "Katagami's design commons: styles, recipes, characters and dresses, each reviewed before it is public."
  pure val roles: List[str] = ["owner", "curator"]
  pure val statements: List[Statement] = [
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppPropose), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppDeploy), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppGiveGrant), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppTakeGrant), when: Always },

    // A submission is only ever moved by its item. Whoever sent it in sees how it went, and curators see them all.
    { decide: Permit, who: CallerApp, what: MovesOf({ record: "Submission", moves: ["open", "accept", "decline", "take_back"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: ReadsOf({ record: "Submission", fields: AllFields }), when: WhenHolds("is_submitter") },
    { decide: Permit, who: CallerAgent, what: ReadsOf({ record: "Submission", fields: AllFields }), when: WhenHolds("is_submitter") },
    { decide: Permit, who: HasRole("curator"), what: ReadsOf({ record: "Submission", fields: AllFields }), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ReadsOf({ record: "Submission", fields: AllFields }), when: Always },

    // Every kind of item: a person or their agent makes and submits their own, curators decide, and all may read what
    // is published. The public isn't told who the author is by id, or what curators wrote.
    { decide: Permit, who: CallerApp, what: MovesOf({ record: "Ingredient", moves: ["link"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: MovesOf({ record: "Ingredient", moves: ["create"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: MovesOf({ record: "Ingredient", moves: ["edit", "submit", "withdraw"] }), when: WhenHolds("is_author") },
    { decide: Permit, who: CallerPerson, what: ReadsOf({ record: "Ingredient", fields: AllFields }), when: WhenHolds("is_author") },
    { decide: Permit, who: CallerAgent, what: MovesOf({ record: "Ingredient", moves: ["create"] }), when: Always },
    { decide: Permit, who: CallerAgent, what: MovesOf({ record: "Ingredient", moves: ["edit", "submit", "withdraw"] }), when: WhenHolds("is_author") },
    { decide: Permit, who: CallerAgent, what: ReadsOf({ record: "Ingredient", fields: AllFields }), when: WhenHolds("is_author") },
    { decide: Permit, who: HasRole("curator"), what: MovesOf({ record: "Ingredient", moves: ["approve", "reject", "publish", "unpublish"] }), when: Always },
    { decide: Permit, who: HasRole("curator"), what: ReadsOf({ record: "Ingredient", fields: AllFields }), when: Always },
    { decide: Permit, who: HasRole("owner"), what: MovesOf({ record: "Ingredient", moves: ["approve", "reject", "publish", "unpublish"] }), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ReadsOf({ record: "Ingredient", fields: AllFields }), when: Always },
    { decide: Permit, who: CallerAnonymous, what: ReadsOf({ record: "Ingredient", fields: OnlyFields(["status", "slug", "name", "summary", "tags", "parents", "credit", "made_with", "kind", "content", "tokens", "picture", "version", "updated_at"]) }), when: WhenHolds("is_published") },
    { decide: Permit, who: CallerPerson, what: ReadsOf({ record: "Ingredient", fields: OnlyFields(["status", "slug", "name", "summary", "tags", "parents", "credit", "made_with", "kind", "content", "tokens", "picture", "version", "updated_at"]) }), when: WhenHolds("is_published") },
    { decide: Permit, who: CallerAgent, what: ReadsOf({ record: "Ingredient", fields: OnlyFields(["status", "slug", "name", "summary", "tags", "parents", "credit", "made_with", "kind", "content", "tokens", "picture", "version", "updated_at"]) }), when: WhenHolds("is_published") },

    { decide: Permit, who: CallerApp, what: MovesOf({ record: "Recipe", moves: ["link"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: MovesOf({ record: "Recipe", moves: ["create"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: MovesOf({ record: "Recipe", moves: ["edit", "submit", "withdraw"] }), when: WhenHolds("is_author") },
    { decide: Permit, who: CallerPerson, what: ReadsOf({ record: "Recipe", fields: AllFields }), when: WhenHolds("is_author") },
    { decide: Permit, who: CallerAgent, what: MovesOf({ record: "Recipe", moves: ["create"] }), when: Always },
    { decide: Permit, who: CallerAgent, what: MovesOf({ record: "Recipe", moves: ["edit", "submit", "withdraw"] }), when: WhenHolds("is_author") },
    { decide: Permit, who: CallerAgent, what: ReadsOf({ record: "Recipe", fields: AllFields }), when: WhenHolds("is_author") },
    { decide: Permit, who: HasRole("curator"), what: MovesOf({ record: "Recipe", moves: ["approve", "reject", "publish", "unpublish"] }), when: Always },
    { decide: Permit, who: HasRole("curator"), what: ReadsOf({ record: "Recipe", fields: AllFields }), when: Always },
    { decide: Permit, who: HasRole("owner"), what: MovesOf({ record: "Recipe", moves: ["approve", "reject", "publish", "unpublish"] }), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ReadsOf({ record: "Recipe", fields: AllFields }), when: Always },
    { decide: Permit, who: CallerAnonymous, what: ReadsOf({ record: "Recipe", fields: OnlyFields(["status", "slug", "name", "summary", "tags", "parents", "credit", "made_with", "dish_url", "ingredients", "method", "picture", "version", "updated_at"]) }), when: WhenHolds("is_published") },
    { decide: Permit, who: CallerPerson, what: ReadsOf({ record: "Recipe", fields: OnlyFields(["status", "slug", "name", "summary", "tags", "parents", "credit", "made_with", "dish_url", "ingredients", "method", "picture", "version", "updated_at"]) }), when: WhenHolds("is_published") },
    { decide: Permit, who: CallerAgent, what: ReadsOf({ record: "Recipe", fields: OnlyFields(["status", "slug", "name", "summary", "tags", "parents", "credit", "made_with", "dish_url", "ingredients", "method", "picture", "version", "updated_at"]) }), when: WhenHolds("is_published") },

    { decide: Permit, who: CallerApp, what: MovesOf({ record: "MotionStyle", moves: ["link"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: MovesOf({ record: "MotionStyle", moves: ["create"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: MovesOf({ record: "MotionStyle", moves: ["edit", "submit", "withdraw"] }), when: WhenHolds("is_author") },
    { decide: Permit, who: CallerPerson, what: ReadsOf({ record: "MotionStyle", fields: AllFields }), when: WhenHolds("is_author") },
    { decide: Permit, who: CallerAgent, what: MovesOf({ record: "MotionStyle", moves: ["create"] }), when: Always },
    { decide: Permit, who: CallerAgent, what: MovesOf({ record: "MotionStyle", moves: ["edit", "submit", "withdraw"] }), when: WhenHolds("is_author") },
    { decide: Permit, who: CallerAgent, what: ReadsOf({ record: "MotionStyle", fields: AllFields }), when: WhenHolds("is_author") },
    { decide: Permit, who: HasRole("curator"), what: MovesOf({ record: "MotionStyle", moves: ["approve", "reject", "publish", "unpublish"] }), when: Always },
    { decide: Permit, who: HasRole("curator"), what: ReadsOf({ record: "MotionStyle", fields: AllFields }), when: Always },
    { decide: Permit, who: HasRole("owner"), what: MovesOf({ record: "MotionStyle", moves: ["approve", "reject", "publish", "unpublish"] }), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ReadsOf({ record: "MotionStyle", fields: AllFields }), when: Always },
    { decide: Permit, who: CallerAnonymous, what: ReadsOf({ record: "MotionStyle", fields: OnlyFields(["status", "slug", "name", "summary", "tags", "parents", "credit", "made_with", "style", "sample", "picture", "version", "updated_at"]) }), when: WhenHolds("is_published") },
    { decide: Permit, who: CallerPerson, what: ReadsOf({ record: "MotionStyle", fields: OnlyFields(["status", "slug", "name", "summary", "tags", "parents", "credit", "made_with", "style", "sample", "picture", "version", "updated_at"]) }), when: WhenHolds("is_published") },
    { decide: Permit, who: CallerAgent, what: ReadsOf({ record: "MotionStyle", fields: OnlyFields(["status", "slug", "name", "summary", "tags", "parents", "credit", "made_with", "style", "sample", "picture", "version", "updated_at"]) }), when: WhenHolds("is_published") },

    { decide: Permit, who: CallerApp, what: MovesOf({ record: "Character", moves: ["link"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: MovesOf({ record: "Character", moves: ["create"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: MovesOf({ record: "Character", moves: ["edit", "submit", "withdraw"] }), when: WhenHolds("is_author") },
    { decide: Permit, who: CallerPerson, what: ReadsOf({ record: "Character", fields: AllFields }), when: WhenHolds("is_author") },
    { decide: Permit, who: CallerAgent, what: MovesOf({ record: "Character", moves: ["create"] }), when: Always },
    { decide: Permit, who: CallerAgent, what: MovesOf({ record: "Character", moves: ["edit", "submit", "withdraw"] }), when: WhenHolds("is_author") },
    { decide: Permit, who: CallerAgent, what: ReadsOf({ record: "Character", fields: AllFields }), when: WhenHolds("is_author") },
    { decide: Permit, who: HasRole("curator"), what: MovesOf({ record: "Character", moves: ["approve", "reject", "publish", "unpublish"] }), when: Always },
    { decide: Permit, who: HasRole("curator"), what: ReadsOf({ record: "Character", fields: AllFields }), when: Always },
    { decide: Permit, who: HasRole("owner"), what: MovesOf({ record: "Character", moves: ["approve", "reject", "publish", "unpublish"] }), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ReadsOf({ record: "Character", fields: AllFields }), when: Always },
    { decide: Permit, who: CallerAnonymous, what: ReadsOf({ record: "Character", fields: OnlyFields(["status", "slug", "name", "summary", "tags", "parents", "credit", "made_with", "profile", "media", "picture", "version", "updated_at"]) }), when: WhenHolds("is_published") },
    { decide: Permit, who: CallerPerson, what: ReadsOf({ record: "Character", fields: OnlyFields(["status", "slug", "name", "summary", "tags", "parents", "credit", "made_with", "profile", "media", "picture", "version", "updated_at"]) }), when: WhenHolds("is_published") },
    { decide: Permit, who: CallerAgent, what: ReadsOf({ record: "Character", fields: OnlyFields(["status", "slug", "name", "summary", "tags", "parents", "credit", "made_with", "profile", "media", "picture", "version", "updated_at"]) }), when: WhenHolds("is_published") },

    { decide: Permit, who: CallerApp, what: MovesOf({ record: "Dress", moves: ["link"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: MovesOf({ record: "Dress", moves: ["create"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: MovesOf({ record: "Dress", moves: ["edit", "submit", "withdraw"] }), when: WhenHolds("is_author") },
    { decide: Permit, who: CallerPerson, what: ReadsOf({ record: "Dress", fields: AllFields }), when: WhenHolds("is_author") },
    { decide: Permit, who: CallerAgent, what: MovesOf({ record: "Dress", moves: ["create"] }), when: Always },
    { decide: Permit, who: CallerAgent, what: MovesOf({ record: "Dress", moves: ["edit", "submit", "withdraw"] }), when: WhenHolds("is_author") },
    { decide: Permit, who: CallerAgent, what: ReadsOf({ record: "Dress", fields: AllFields }), when: WhenHolds("is_author") },
    { decide: Permit, who: HasRole("curator"), what: MovesOf({ record: "Dress", moves: ["approve", "reject", "publish", "unpublish"] }), when: Always },
    { decide: Permit, who: HasRole("curator"), what: ReadsOf({ record: "Dress", fields: AllFields }), when: Always },
    { decide: Permit, who: HasRole("owner"), what: MovesOf({ record: "Dress", moves: ["approve", "reject", "publish", "unpublish"] }), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ReadsOf({ record: "Dress", fields: AllFields }), when: Always },
    { decide: Permit, who: CallerAnonymous, what: ReadsOf({ record: "Dress", fields: OnlyFields(["status", "slug", "name", "summary", "tags", "parents", "credit", "made_with", "language", "css", "kit_version", "version", "updated_at"]) }), when: WhenHolds("is_published") },
    { decide: Permit, who: CallerPerson, what: ReadsOf({ record: "Dress", fields: OnlyFields(["status", "slug", "name", "summary", "tags", "parents", "credit", "made_with", "language", "css", "kit_version", "version", "updated_at"]) }), when: WhenHolds("is_published") },
    { decide: Permit, who: CallerAgent, what: ReadsOf({ record: "Dress", fields: OnlyFields(["status", "slug", "name", "summary", "tags", "parents", "credit", "made_with", "language", "css", "kit_version", "version", "updated_at"]) }), when: WhenHolds("is_published") },
  ]
}
