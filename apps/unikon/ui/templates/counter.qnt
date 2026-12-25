module counter_record {
  import temper.* from "./temper"

  type CounterId = Id
  type Status = Open | Closed
  type Row = {
    status: Status,
    title: str,
    count: int,
    last_by: Option[User],
  }
  type Msg = NoMsgs
  type Ask = NoAsks
  type OpenIn = { title: str }
  type StepIn = { amount: int }

  pure val record: RecordDecl = { name: "Counter", status: "status" }
  pure val moves: List[MoveDecl[Status]] = [
    { name: "open", from: FirstMove },
    { name: "add", from: Statuses([Open]) },
    { name: "take", from: Statuses([Open]) },
    { name: "close", from: Statuses([Open]) },
    { name: "reopen", from: Statuses([Closed]) },
  ]
  pure val marks: List[Mark] = [
    Indexed("title"),
    StatusSays({ status: "Open", says: "Counting" }),
    StatusSays({ status: "Closed", says: "Closed" }),
    MoveSays({ move: "open", says: "Start a counter" }),
    MoveSays({ move: "add", says: "Add" }),
    MoveSays({ move: "take", says: "Take away" }),
    MoveSays({ move: "close", says: "Close" }),
    MoveSays({ move: "reopen", says: "Open again" }),
  ]
  pure val initial: Row = {
    status: Open,
    title: "Counter",
    count: 0,
    last_by: None,
  }

  pure def open_guard(i: OpenIn, c: Ctx): bool = require(i.title != "", "A counter needs a title.")
  pure def open_apply(i: OpenIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      status: Open,
      title: i.title,
      count: 0,
      last_by: acting_for(c),
    },
    follow: [],
  }

  pure def add_guard(t: Row, i: StepIn, c: Ctx): bool = require(i.amount >= 1 and i.amount <= 100, "Add from 1 to 100 at a time.")
  pure def add_apply(t: Row, i: StepIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, count: t.count + i.amount, last_by: acting_for(c) },
    follow: [],
  }

  pure def take_guard(t: Row, i: StepIn, c: Ctx): bool = and {
    require(i.amount >= 1, "Take away at least 1."),
    require(i.amount <= t.count, "There is not that much to take away."),
  }
  pure def take_apply(t: Row, i: StepIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, count: t.count - i.amount, last_by: acting_for(c) },
    follow: [],
  }

  pure def close_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def close_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { ...t, status: Closed }, follow: [] }

  pure def reopen_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def reopen_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { ...t, status: Open }, follow: [] }

  val count_never_negative: bool = rule(
    every(counter_record_rows, x => x.count >= 0),
    "The count never drops below zero.",
  )
}

module automaton_name {
  import temper.* from "./temper"
  import counter_record as counter_record

  pure val statements: List[Statement] = [
    { decide: Permit, who: CallerPerson, what: ChangesOfApp(AppPropose), when: Always },
    { decide: Permit, who: CallerPerson, what: ChangesOfApp(AppDeploy), when: Always },
    { decide: Permit, who: CallerPerson, what: MovesOf({ record: "Counter", moves: ["open", "add", "take", "close", "reopen"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: ReadsOf({ record: "Counter", fields: AllFields }), when: Always },
  ]
}
