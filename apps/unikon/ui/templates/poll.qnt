module poll_record {
  import temper.* from "./temper"

  type PollId = Id
  type Status = Voting | Decided
  type Choice = First | Second
  type Row = {
    status: Status,
    question: str,
    first: str,
    second: str,
    votes: User -> Choice,
    first_votes: int,
    second_votes: int,
  }
  type Msg = NoMsgs
  type Ask = NoAsks
  type AskIn = { question: str, first: str, second: str }
  type VoteIn = { choice: Choice }

  pure val record: RecordDecl = { name: "Poll", status: "status" }
  pure val moves: List[MoveDecl[Status]] = [
    { name: "ask", from: FirstMove },
    { name: "vote", from: Statuses([Voting]) },
    { name: "decide", from: Statuses([Voting]) },
  ]
  pure val marks: List[Mark] = [
    Indexed("question"),
    StatusSays({ status: "Voting", says: "Taking votes" }),
    StatusSays({ status: "Decided", says: "Decided" }),
    MoveSays({ move: "ask", says: "Ask a question" }),
    MoveSays({ move: "vote", says: "Vote" }),
    MoveSays({ move: "decide", says: "Close the vote" }),
  ]
  pure val initial: Row = {
    status: Voting,
    question: "Question",
    first: "Yes",
    second: "No",
    votes: Map(),
    first_votes: 0,
    second_votes: 0,
  }

  pure def one(yes: bool): int = if (yes) 1 else 0

  pure def ask_guard(i: AskIn, c: Ctx): bool = and {
    require(i.question != "", "Ask something."),
    require(i.first != "" and i.second != "", "A poll needs two answers."),
  }
  pure def ask_apply(i: AskIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      status: Voting,
      question: i.question,
      first: i.first,
      second: i.second,
      votes: Map(),
      first_votes: 0,
      second_votes: 0,
    },
    follow: [],
  }

  pure def vote_guard(t: Row, i: VoteIn, c: Ctx): bool = require(not(t.votes.has(caller_user(c))), "You have voted already.")
  pure def vote_apply(t: Row, i: VoteIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      ...t,
      votes: t.votes.put(caller_user(c), i.choice),
      first_votes: t.first_votes + one(i.choice == First),
      second_votes: t.second_votes + one(i.choice == Second),
    },
    follow: [],
  }

  pure def decide_guard(t: Row, i: NoInput, c: Ctx): bool = require(t.first_votes != t.second_votes, "It is a tie.")
  pure def decide_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = { next: { ...t, status: Decided }, follow: [] }

  val one_vote_each: bool = rule(
    every(poll_record_rows, p => p.first_votes + p.second_votes == size(p.votes)),
    "There are as many votes as people who voted.",
  )
  pure def decided_stays(old: Row, new: Row): bool =
    step_rule((old.status == Decided) implies (new.first_votes == old.first_votes and new.second_votes == old.second_votes), "A decided poll takes no more votes.")
}

module automaton_name {
  import temper.* from "./temper"
  import poll_record as poll_record

  pure val statements: List[Statement] = [
    { decide: Permit, who: CallerPerson, what: ChangesOfApp(AppPropose), when: Always },
    { decide: Permit, who: CallerPerson, what: ChangesOfApp(AppDeploy), when: Always },
    { decide: Permit, who: CallerPerson, what: MovesOf({ record: "Poll", moves: ["ask", "vote", "decide"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: ReadsOf({ record: "Poll", fields: AllFields }), when: Always },
  ]
}
