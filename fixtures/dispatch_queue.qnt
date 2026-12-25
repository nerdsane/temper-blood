module queue_record {
  import temper.* from "./temper"

  type QueueId = Id
  type Phase = Open | Stalled | Closed
  type Row = {
    phase: Phase,
    title: str,
    owner: User,
    opened_by: Option[User],
    capacity: int,
    pending: List[str],
    queued: int,
    running: int,
    workers: Set[str],
    load: Map[str, int],
    last_job: Option[str],
    leased_at: Time,
    expires_at: Time,
  }
  type Msg = NoMsgs
  type Ask = NoAsks
  type OpenIn = { title: str, capacity: int }
  type JobIn = { job: str }
  type WorkerIn = { worker: str }

  pure val record: RecordDecl = { name: "Queue", status: "phase" }
  pure val moves: List[MoveDecl[Phase]] = [
    { name: "open", from: FirstMove },
    { name: "join", from: Statuses([Open]) },
    { name: "leave", from: Statuses([Open]) },
    { name: "enqueue", from: Statuses([Open]) },
    { name: "dispatch", from: Statuses([Open]) },
    { name: "finish", from: Statuses([Open]) },
    { name: "expire", from: Statuses([Open]) },
    { name: "recover", from: Statuses([Stalled]) },
    { name: "close", from: Statuses([Open, Stalled]) },
  ]
  // Every dispatch starts it again, so it fires only once no job was handed out for its whole length.
  pure val timers: List[TimerDecl] = [
    { name: "lease", fires: "expire", when: WaitFor(seconds(30)) },
  ]
  pure val marks: List[Mark] = [
    Indexed("title"),
    Indexed("expires_at"),
    StatusSays({ status: "Open", says: "Handing out jobs" }),
    StatusSays({ status: "Stalled", says: "Workers went quiet" }),
    StatusSays({ status: "Closed", says: "Closed" }),
    MoveSays({ move: "enqueue", says: "Add a job" }),
    MoveSays({ move: "dispatch", says: "Hand the next job to a worker" }),
    MoveSays({ move: "recover", says: "Start again with new workers" }),
  ]

  pure def is_owner(t: Row, c: Ctx): bool = Some(t.owner) == acting_for(c)

  pure def open_guard(i: OpenIn, c: Ctx): bool = and {
    require(i.title != "", "A queue needs a title."),
    require(i.capacity >= 1 and i.capacity <= 100, "A queue holds from 1 to 100 jobs."),
  }
  pure def open_apply(i: OpenIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      phase: Open,
      title: i.title,
      owner: caller_user(c),
      opened_by: acting_for(c),
      capacity: i.capacity,
      pending: [],
      queued: 0,
      running: 0,
      workers: Set(),
      load: Map(),
      last_job: None,
      leased_at: now(c),
      expires_at: now(c) + seconds(30),
    },
    follow: [],
  }

  pure def join_guard(t: Row, i: WorkerIn, c: Ctx): bool = and {
    require(i.worker != "", "A worker needs a name."),
    require(not(t.workers.contains(i.worker)), "This worker joined already."),
  }
  pure def join_apply(t: Row, i: WorkerIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, workers: t.workers.union(Set(i.worker)), load: t.load.put(i.worker, 0) },
    follow: [],
  }

  pure def leave_guard(t: Row, i: WorkerIn, c: Ctx): bool =
    require(or_else(t.load.get(i.worker), 1) == 0, "Only a worker with no job left can leave.")
  pure def leave_apply(t: Row, i: WorkerIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, workers: t.workers.exclude(Set(i.worker)), load: t.load.remove(i.worker) },
    follow: [],
  }

  pure def enqueue_guard(t: Row, i: JobIn, c: Ctx): bool = and {
    require(i.job != "", "A job needs a name."),
    require(t.queued + t.running < t.capacity, "The queue is full."),
    require(not(t.pending.contains(i.job)), "This job is waiting already."),
  }
  pure def enqueue_apply(t: Row, i: JobIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, pending: t.pending.append(i.job), queued: t.queued + 1 },
    follow: [],
  }

  pure def dispatch_guard(t: Row, i: WorkerIn, c: Ctx): bool = and {
    require(t.queued > 0, "No job is waiting."),
    require(i.worker.in(t.workers), "Only a worker that joined gets a job."),
    require(or_else(t.load.get(i.worker), 0) < 1, "This worker has a job already."),
  }
  pure def dispatch_apply(t: Row, i: WorkerIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: {
      ...t,
      pending: tail(t.pending),
      last_job: head(t.pending),
      queued: t.queued - 1,
      running: t.running + 1,
      load: t.load.put(i.worker, or_else(t.load.get(i.worker), 0) + 1),
      leased_at: now(c),
      expires_at: now(c) + seconds(30),
    },
    follow: [ArmTimer({ timer: "lease", input: DoExpire(Nothing) })],
  }

  pure def finish_guard(t: Row, i: WorkerIn, c: Ctx): bool = and {
    require(t.running > 0, "No job is running."),
    require(or_else(t.load.get(i.worker), 0) > 0, "This worker has no job."),
  }
  pure def finish_apply(t: Row, i: WorkerIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, running: t.running - 1, load: t.load.put(i.worker, or_else(t.load.get(i.worker), 1) - 1) },
    follow: if (t.running == 1) [CancelTimer("lease")] else [],
  }

  pure def expire_guard(t: Row, i: NoInput, c: Ctx): bool = and {
    require(by_timer(c), "Only the lease running out stalls a queue."),
    require(t.running > 0, "No job is running."),
    require(now(c) >= t.expires_at, "The lease has not run out."),
  }
  // The workers that went quiet have to join again, and what they held is gone.
  pure def expire_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, phase: Stalled, running: 0, workers: Set(), load: Map() },
    follow: [],
  }

  pure def recover_guard(t: Row, i: NoInput, c: Ctx): bool = true
  pure def recover_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, phase: Open },
    follow: [],
  }

  pure def close_guard(t: Row, i: NoInput, c: Ctx): bool = and {
    require(t.running == 0, "A queue closes once its workers are done."),
    require(size(t.pending) == 0, "A queue closes once it is empty."),
  }
  pure def close_apply(t: Row, i: NoInput, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, phase: Closed },
    follow: [],
  }

  val within_capacity: bool = rule(
    every(queue_record_rows, q => q.queued + q.running <= q.capacity),
    "A queue never holds more jobs than it has room for.",
  )
  val counts_never_negative: bool = rule(
    every(queue_record_rows, q => q.queued >= 0 and q.running >= 0),
    "No count of jobs drops below zero.",
  )
  val lease_is_thirty_seconds: bool = rule(
    every(queue_record_rows, q => q.expires_at == q.leased_at + seconds(30)),
    "A lease runs out thirty seconds after it was given.",
  )
  val queued_counts_pending: bool = rule(
    every(queue_record_rows, q => q.queued == length(q.pending)),
    "The count of waiting jobs is how many are waiting.",
  )
  val every_worker_has_a_load: bool = rule(
    every(queue_record_rows, q => q.workers == keys(q.load)),
    "The workers are just those with a load.",
  )
  pure def closed_stays_closed(old: Row, new: Row): bool =
    step_rule(old.phase == Closed implies new.phase == Closed, "A closed queue stays closed.")
}

module dispatch_queue {
  import temper.* from "./temper"
  import queue_record as queue_record

  pure val roles: List[str] = ["owner"]
  pure val agent_kinds: List[str] = ["worker"]
  pure val statements: List[Statement] = [
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppPropose), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppDeploy), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppGiveGrant), when: Always },
    { decide: Permit, who: HasRole("owner"), what: ChangesOfApp(AppTakeGrant), when: Always },
    { decide: Permit, who: HasRole("owner"), what: MovesOf({ record: "Queue", moves: ["open", "enqueue", "expire"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: MovesOf({ record: "Queue", moves: ["recover", "close"] }), when: WhenHolds("is_owner") },
    { decide: Permit, who: CallerAgentOfKind("worker"), what: MovesOf({ record: "Queue", moves: ["join", "leave", "dispatch", "finish"] }), when: Always },
    { decide: Permit, who: CallerPerson, what: ReadsOf({ record: "Queue", fields: AllFields }), when: Always },
    { decide: Permit, who: CallerAgentOfKind("worker"), what: ReadsOf({ record: "Queue", fields: OnlyFields(["phase", "pending", "workers", "load", "expires_at"]) }), when: Always },
  ]
}
