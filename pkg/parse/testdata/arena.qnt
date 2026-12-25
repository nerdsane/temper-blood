// Matches that report themselves to a hall. The two use what the other fixtures leave out: a record that opens
// itself (`Opening`), one copied in from elsewhere (`Imported`), cases that carry something, lambdas, `match`,
// helpers, names for callers and a timer whose wait is in the record.
module hall_record {
  import temper.* from "./temper"

  type HallId = Id
  type HallStatus = | Counting
  type Stage = | Waiting | Playing | Over
  type Row = { status: HallStatus, stages: str -> Stage, wins: User -> int, told: int }
  type Msg = NoMsgs
  type Ask = NoAsks
  type NewsIn = { stage: Stage, winner: Opt[User] }

  pure val record: RecordDecl = { name: "Hall", status: "status" }
  pure val moves: List[MoveDecl[HallStatus]] = [
    { name: "report", from: Opening([Counting]) },
    { name: "tidy", from: Statuses([Counting]) },
  ]
  pure val initial: Row = { status: Counting, stages: Map(), wins: Map(), told: 0 }

  pure def bump(counts: a -> int, key: a): a -> int =
    counts.put(key, (if (counts.keys().contains(key)) counts.get(key) else 0) + 1)

  pure def report_guard(t: Row, i: NewsIn, c: Ctx): bool = require(by_message(c), "Only a match reports itself.")
  pure def report_apply(t: Row, i: NewsIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    val from = as_text(sender(c))
    val wins = match i.winner {
      | Some(u) => bump(t.wins, u)
      | None => t.wins
    }
    { next: { ...t, stages: t.stages.put(from, i.stage), wins: wins, told: t.told + 1 }, follow: [] }
  }

  pure def tidy_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def tidy_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    val open = t.stages.keys().filter(k => t.stages.get(k) != Over)
    { next: { ...t, stages: open.mapBy(k => t.stages.get(k)) }, follow: [] }
  }

  val wins_are_told: bool = rule(
    every(hall_record_rows, h => h.wins.keys().forall(u => h.wins.get(u) >= 1) and h.wins.keys().fold(0, (sum, u) => sum + h.wins.get(u)) <= h.told),
    "Nobody has more wins than matches were told.")
}

module match_record {
  import temper.* from "./temper"
  import hall_record as hall_record

  type MatchId = Id
  type MatchStatus = Lobby | Live | Done
  type Shooter = Human(User) | Bot | Nobody
  type Row = {
    status: MatchStatus, name: str, hall: hall_record::HallId, joined: User -> Time, turn: Shooter, shots: List[int],
    winner: Opt[User], turn_ms: Millis, opened_by: Opt[User],
  }
  type Msg = NoMsgs
  type Ask = NoAsks
  type OpenIn = { name: str, hall: hall_record::HallId }
  type ShootIn = { power: int }
  type CopyIn = { first_at: Time, last_at: Time, entered_at: Time, place: str, name: str, hall: hall_record::HallId, turn: Shooter }

  pure val MAX_PLAYERS: int = 2
  pure val record: RecordDecl = { name: "Match", status: "status" }
  pure val moves: List[MoveDecl[MatchStatus]] = [
    { name: "open", from: FirstMove },
    { name: "copy_in", from: Imported },
    { name: "join", from: Statuses([Lobby]) },
    { name: "start", from: Statuses([Lobby]) },
    { name: "shoot", from: Statuses([Live]) },
    { name: "win", from: Statuses([Live]) },
    { name: "pass_turn", from: Statuses([Live]) },
    { name: "time_out", from: Statuses([Live]) },
  ]
  pure val wire_names: List[WireName] = [
    { quint: "copy_in", wire: "Import" }, { quint: "shoot", wire: "Fire" },
  ]
  pure val timers: List[TimerDecl] = [{ name: "turn", fires: "time_out", when: WaitFromRecord }]
  pure def turn_wait(t: Row): Millis = larger(t.turn_ms, seconds(1))
  pure val on_shot: ModulePaths = { applied: ["win", "pass_turn"], failed: ["time_out"], unknown: [], refused: [] }

  pure def caller(c: Ctx): User = acting_for(c)
  pure def is_in(t: Row, u: User): bool = t.joined.keys().contains(u)
  pure def stage_of(s: MatchStatus): hall_record::Stage =
    if (s == Lobby) hall_record::Waiting else if (s == Done) hall_record::Over else hall_record::Playing
  // Whose turn is next: the server's, once every player has shot.
  pure def after_turn(t: Row): Shooter = match t.turn {
    | Human(u) => Bot
    | Bot => t.joined.keys().fold(Nobody, (first, u) => if (first == Nobody) Human(u) else first)
    | Nobody => Nobody
  }

  pure def open_guard(i: OpenIn, c: Ctx): bool = require(i.name != "", "A match has a name.")
  pure def open_apply(i: OpenIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    val u = caller(c)
    {
      next: {
        status: Lobby, name: i.name, hall: i.hall, joined: Map(u -> c.now), turn: Nobody, shots: [], winner: None,
        turn_ms: seconds(2), opened_by: Some(u),
      },
      follow: [SendToRecord({ to: i.hall, msg: DoReport({ stage: stage_of(Lobby), winner: None }), paths: no_paths })],
    }
  }

  pure def copy_in_guard(i: CopyIn, c: Ctx): bool = require(i.first_at <= i.last_at, "It began before it ended.")
  pure def copy_in_apply(i: CopyIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      status: if (i.place == "Live") Live else if (i.place == "Lobby") Lobby else Done,
      name: i.name, hall: i.hall, joined: Map(), turn: i.turn, shots: [], winner: None, turn_ms: 0, opened_by: None,
    },
    follow: [],
  }

  pure def join_guard(t: Row, i: NoInput, c: Ctx): bool =
    require(not(is_in(t, caller(c))), "You are in already.")
    and require(t.joined.keys().size() < MAX_PLAYERS, "The match is full.")
  pure def join_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] =
    { next: { ...t, joined: t.joined.put(caller(c), c.now) }, follow: [] }

  pure def start_guard(t: Row, i: NoInput, c: Ctx): bool =
    require(is_in(t, caller(c)) and t.opened_by == Some(caller(c)), "Whoever opened the match starts it.")
  pure def start_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, status: Live, turn: Human(caller(c)) },
    follow: [
      ArmTimer({ timer: "turn", input: DoTime_out(Nothing) }),
      SendToRecord({ to: t.hall, msg: DoReport({ stage: stage_of(Live), winner: None }), paths: no_paths }),
    ],
  }

  pure def shoot_guard(t: Row, i: ShootIn, c: Ctx): bool =
    require(t.turn == Human(caller(c)), "It is not your turn.")
    and require(i.power >= 0 and i.power <= 9, "A shot's power is 0 to 9.")
  pure def shoot_apply(t: Row, i: ShootIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, shots: t.shots.append(i.power) },
    follow: [SendToRecord({ to: t.hall, msg: DoTidy(Nothing), paths: on_shot })],
  }

  // Of the moves an answer may go on to, the first whose guard holds is made.
  pure def win_guard(t: Row, i: NoInput, c: Ctx): bool =
    require(by_effect_answer(c), "The answer to a shot.") and require(t.shots.exists(p => p == 9), "No shot hit.")
  pure def win_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    val winner = match t.turn { | Human(u) => Some(u) | _ => None }
    {
      next: { ...t, status: Done, winner: winner, turn: Nobody },
      follow: [
        CancelTimer("turn"),
        SendToRecord({ to: t.hall, msg: DoReport({ stage: stage_of(Done), winner: winner }), paths: no_paths }),
      ],
    }
  }
  pure def pass_turn_guard(t: Row, i: NoInput, c: Ctx): bool = require(by_effect_answer(c), "The answer to a shot.")
  pure def pass_turn_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] =
    { next: { ...t, turn: after_turn(t) }, follow: [ArmTimer({ timer: "turn", input: DoTime_out(Nothing) })] }
  pure def time_out_guard(t: Row, i: NoInput, c: Ctx): bool = require(by_timer(c) or by_effect_answer(c), "A turn times out by itself.")
  pure def time_out_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] =
    { next: { ...t, turn: after_turn(t) }, follow: [ArmTimer({ timer: "turn", input: DoTime_out(Nothing) })] }

  val never_too_many: bool = rule(every(match_record_rows, m => m.joined.keys().size() <= MAX_PLAYERS), "A match never has more than two players.")
  val a_winner_ends_it: bool = rule(every(match_record_rows, m => m.winner == None or m.status == Done), "Only a match that is over has a winner.")
  pure def shots_stay(old: Row, new: Row): bool = step_rule(new.shots.size() >= old.shots.size(), "A shot is never taken back.")
}

module arena {
  import temper.* from "./temper"
  import hall_record as hall_record
  import match_record as match_record

  pure val summary: str = "Matches, and a hall that hears of them."
  pure val roles: List[str] = ["owner"]
  // Only people are permitted, so what a match does by itself is done as whoever set it off.
  pure val statements: List[Statement] = [
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppPropose), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppDeploy), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ReadsOfApp(AppEventStream), when: Always },
    { decide: Permit, who: CallerPerson, what: MovesOf({ record: "Match", moves: ["open", "copy_in", "join", "start", "shoot", "win", "pass_turn", "time_out"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: MovesOf({ record: "Hall", moves: ["report", "tidy"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: ReadsOf({ record: "Match", fields: AllFields }), when: Always },
    { decide: Permit, who: CallerPerson, what: ReadsOf({ record: "Hall", fields: AllFields }), when: Always },
  ]
}
