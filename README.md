# temper-blood

A Blood-native implementation of Temper: a governed state-machine kernel built directly on Blood `v0.0.20`, `pkg/verify` (in-process exhaustive BFS admission), and `temperd-blood` (single-owner leases, pure-Blood `bsqlite` + TLTX durability, and durable timers).

Separate from `nerdsane/temperd-blood` (the standalone durable actor engine).

## Packages

- `pkg/ir` — Immutable Temper IR, value model, bundle digest, and optimistic evolution compatibility checks.
- `pkg/parse` — Direct Quint (`.qnt`) parser and lowering to IR (no `// temper:generated` text-pasting), and the static type checker.
- `pkg/policy` — Default-deny Cedar-style policy evaluator (`Permit` / `Forbid`) and sealed door non-disclosure boundary.
- `pkg/step` — Deterministic guard/apply evaluator, follow-ons, and hash-chained per-record event log.
- `pkg/admit` — Millisecond admission using Blood's `pkg/verify` BFS directly over `temper_step` + Policy & Proof Sheet output.
- `pkg/serve` — The `temper-blood` command: checks an automaton, and serves automatons over HTTP from several processes that share one store. Records are durable actors on the vendored `temperd` cores.

## Quickstart

Needs Blood `v0.0.20` on the `PATH`. The demo also needs `curl`, `python3` and ports 18001, 18002 and 18080.

```sh
blood build pkg/serve --release -o /tmp/temper-blood

# Check an automaton: its policy and proofs (exit 0), or the run that breaks a rule (exit 1)
/tmp/temper-blood admit fixtures/watchloop.qnt

# Run watchloop.qnt on two nodes, kill -9 one, trip the breaker, evolve it to version 2
bash scripts/demo_watchloop.sh /tmp/temper-blood
```

By hand:

```sh
/tmp/temper-blood serve --node n1 --port 18001 --store /tmp/tb/store --data /tmp/tb/n1 --lease-ms 1500 \
  --door-override target_health=http://127.0.0.1:18080 --vault-key probe_token=some-key &

curl -X POST --data-binary @fixtures/watchloop.qnt http://127.0.0.1:18001/apps
curl -X POST -H 'X-Caller-Role: owner' -H 'X-Caller-Person: ada' \
  -d '{"title":"api","budget":100,"max_retries":2,"req_id":"c1"}' \
  http://127.0.0.1:18001/apps/watchloop/Probe/p1/create
curl -H 'X-Caller-Person: ada' http://127.0.0.1:18001/apps/watchloop/Probe/p1/events
```

Start a second node with another `--node`, `--port` and `--data`, and the same `--store`, `--lease-ms`, doors and keys.

## Collections, times and types

`fixtures/dispatch_queue.qnt` uses all of this: a job queue with a `List[str]` of waiting jobs, a `Set[str]` of workers, a `Map[str, int]` of their load, and a lease that runs out after 30 seconds.

| Type | Written as | What it takes |
| --- | --- | --- |
| `List[T]` | `[]`, `[a, b]` | `length`, `append`, `contains`, `head` (an `Option`), `tail` |
| `Set[T]` | `Set()`, `Set(a, b)` | `size`, `contains` or `in`, `union`, `exclude`, `add` |
| `Map[K, V]` or `K -> V` | `Map()`, `Map(k -> v)` | `size`, `has`, `get` (an `Option`), `put`, `remove`, `keys` |

Each word works as a call and after a dot: `append(xs, x)` is `xs.append(x)`. `length` also takes a `str`. In JSON a list and a set are arrays. A map is an object if its keys are text, and else an array of `[key, value]`.

- **Times.** `now(c) + seconds(30)` is a `Time`, and one `Time` less another is a number of milliseconds. Going past 64 bits refuses the move.
- **The caller's user.** `acting_for(c)` is an `Option[User]`. `caller_user(c)` is a `User`, for a move that needs one, and refuses the move when no person is behind the call. A predicate or a rule can't use it: there, write `Some(t.owner) == acting_for(c)`.
- **Types are checked before anything runs.** A text plus a number, a field given another type, a guard that is no `bool` or a comparison of two types is a 422 with the code `TypeErrors` and every place that is wrong.

## HTTP

| Request | Answer |
| --- | --- |
| `GET /health` | This node, whether it scans for timers, and the automatons in the store |
| `POST /apps` | Quint text, or `{"source"}`. 200 with the proofs, 422 with the counterexample, 409 if another automaton has the name |
| `POST /apps/<app>/evolve` | `{"base_version","source"}`. 200, 409 for a stale base, 422, or 403 unless the caller may both propose and deploy |
| `GET /apps/<app>/sheet` | The policy and proof sheet as text |
| `POST /apps/<app>/<record>/<id>/<move>` | The move's inputs, with an optional `req_id`. 200, 400 with the automaton's own refusal, 403, 404, or 503 if another node has the record |
| `GET /apps/<app>/<record>/<id>` | The fields this caller may read |
| `GET /apps/<app>/<record>/<id>/events` | The log, and whether its hash chain holds |

The caller is named by `X-Caller-Role` (several with commas), `X-Caller-Person`, `X-Caller-Agent` and `X-Caller-Agent-Kind`. With none of them the caller is anonymous.

## How it holds together

- A move writes its row, its event, its timers, its effects and its `req_id` in one SQLite transaction. The answer leaves once the change file is in the store and the lease is still held.
- Calls through doors, messages to other records and intents are saved with the move that asks for them, each with a timer. They leave after the commit and are sent again until an answer commits, so a node that dies in between loses none.
- `apps/<app>/current.json` is the one conditional write that deploys a version. Every node reads it before each run, so a record held by one node follows a version deployed on another.

## Measured

On an Apple laptop, 25 December 2026, release build. These are single runs, not a benchmark.

| What | Result |
| --- | --- |
| Admission of `watchloop.qnt` | 564 states, 1,488 transitions, 2.6 to 8.4 ms |
| Admission of `bloody_temper.qnt` | 471 states and 14,049 transitions over two records, 39 ms |
| Admission of `dispatch_queue.qnt` | 1,810 states, 6,531 transitions, about 60 ms of CPU. 77 to 850 ms by the clock, with 60 to 110 other jobs waiting for the same cores |
| Version 2 of `watchloop` in the demo | 1,128 states, 3,672 transitions, 5.5 to 19 ms |
| `kill -9` to the next node's call to the target | about 5 s with a 1.5 s lease, in 4 of 4 runs. The timer was itself due 5 s after the last check |
| The whole demo | 31 s |
| `pkg/serve` | 24 tests pass, 0 lint findings, no `unsafe` |

## Limits

- **Nobody is authenticated.** The caller headers are believed. Nodes listen on 127.0.0.1 only and need something in front that sets those headers. `POST /apps` and the sheet ask for no caller at all.
- **No TLS and no name lookup.** A door declared as `https`, or by a host name, needs a `--door-override` to an `http` IP address.
- **Modules are not run.** A `RunModule` goes to its refused path. A door's middleware (`door_auth` in `watchloop`) is skipped, and its keys go as plain headers, `X-Key-probe-token` for `probe_token`.
- A key given with `--vault-key` can be read in the process list. It is in no log, record or answer.
- Proofs cover the sampled callers, times and inputs. A rule that still breaks at run time refuses the move.
- The event hash covers the move, statuses, cause and time. It does not cover the caller or the row, so a change to those alone is not found.
- The SMT proof (`temper_admit.verify_smt`, a library call that `admit` does not make) is not told of lists, sets or maps. It answers `Unknown` for a rule that reads one, and for a rule that needs a guard on one. It still proves the rules on numbers and times of the same record.
- The walk tries small collections as inputs: none, one item and two.
- A door may be called more than once for one effect, with the same `Idempotency-Key` each time if it `honours_keys`. A door with `at_most_once` is not called again: the outcome is unknown.
- An answer that comes late can be taken by a later check that waits for the same move. The automaton has to tell them apart if that matters.
- Nodes do not pass requests on. The one that lacks the lease answers 503 with the holder's name, and a client has to go there.
- A node holds `lease_ms / 60` records at once, 25 at 1,500 ms. The one used least recently gives up its place.
- The store is a directory with `flock` and `rename`, for processes on one machine. Its files start with a version line, so `v1.qnt` there is not plain Quint.
- `X-Caller-Group` does not exist, so a policy statement for a group matches nobody.
- Events and `req_id`s are kept for ever, and reading a log reads all of it. Admission runs on the serving thread, so an automaton that takes longer than a lease to check would cost the node its leases.
