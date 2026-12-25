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
mkdir -p /tmp/tb && (umask 077; echo 'probe_token=some-key' > /tmp/tb/vault)
/tmp/temper-blood serve --node n1 --port 18001 --store /tmp/tb/store --data /tmp/tb/n1 --lease-ms 1500 \
  --door-override target_health=http://127.0.0.1:18080 --vault-file /tmp/tb/vault &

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
| `GET /apps/<app>/sheet` or `/$sheet` | The policy and proof sheet as text, with a state diagram for each record type. `/$sheet` with `Accept: application/json` gives `{"lines":[..]}` |
| `GET /apps/<app>/openapi.json` | The automaton as OpenAPI 3.1: its records, its moves with their inputs, and which doors read which keys |
| `GET /apps/<app>/stream` | The automaton's moves as server-sent events, for as long as the connection stands |
| `DELETE /apps/<app>` or `/tenants/<tenant>/apps/<app>` | Retire the automaton for good. 403 unless the caller may delete it. After it, every request for the automaton is a 410 |
| `POST /apps/<app>/<record>/<id>/<move>` | The move's inputs, with an optional `req_id`. 200, 400 with the automaton's own refusal, 403, 404, or 503 if another node has the record |
| `GET /apps/<app>/<record>/<id>` | The fields this caller may read |
| `GET /apps/<app>/<record>/<id>/events` | The log, and whether its hash chain holds |
| `GET /apps/<app>/<Record>` | `{"rows":[{"id","fields"}],"next","count"}`, of what this caller may read |
| `GET /apps/<app>/<Record>('<id>')` | `{"id","fields"}`. The fields have `created` and `updated` among them, in milliseconds |
| `POST /apps/<app>/<Record>('<id>')/App.<move>` | The move's inputs. An `Idempotency-Key` header does what `req_id` does, and comes before it |
| `POST /hooks/<app>/<route>` | Make the move of a `RouteDoor`, for a request whose signature holds |

The three `<Record>` paths are UniKon's, and also work with `tdata/` before the record type. Without it, a list needs a record type that starts with a capital.

A refusal is `{"ok":false,"code","names","why","reason","retryable","would_pass"}`. `why` and `reason` are the same sentence. `names` is the move, field or rule it is about. The code is `PlaceRefused` (with the statuses that would do in `would_pass`), `GuardRefused`, `RuleRefused`, `InputRefused`, `PolicyDenied`, `Unauthorized`, `NotFound`, `Conflict`, `Gone` or `Unavailable`.

### Lists

- `$top` is 1 to 200, and 50 if it is left out.
- `$filter` is `field eq 'text'`, `field eq 3`, `eq true` or `eq null`, with `and` between several. `status` stands for the status field. A quote in a text is written twice. A field the caller may not read matches nothing.
- `$orderby` is `created` or `updated`, with `asc` (as it is without) or `desc`.
- `next` is a query for the page after, `?$skiptoken=<cursor>`. Send it with the same `$orderby`. `$cursor` takes it too, whole or only the cursor.
- `$select` names the fields to show. Any other option is a 400.

### Callers

Set `TEMPER_JWT_SECRET` and a caller is who their `Authorization: Bearer <jwt>` says, and no one else. The token is signed with HS256 and has an `exp`, which holds to the second. `sub` is the person, `agent` and `agent_kind` the agent, and `roles` and `groups` are lists. With `TEMPER_JWT_AUDIENCE` it also has to name that audience in `aud`. A request with no token is anonymous, one with a bad token is a 401, and deploying a new automaton needs a token.

Without that secret the caller is named by `X-Caller-Role` and `X-Caller-Group` (several with commas), `X-Caller-Person`, `X-Caller-Agent` and `X-Caller-Agent-Kind`, and these are believed. With none of them the caller is anonymous.

`TEMPER_AUTH_TOKEN` is one bearer token for the whole node. Every request but a `GET` has to bring it, or a caller's token if there is a token secret.

### Keys

`--vault-file <path>` or `TEMPER_VAULT_FILE` names a file of `KEY=VALUE` lines. It has to be a file that only its owner can read (mode 600), or the node does not start. `--vault-key` gives one key on the command line and wins over the file.

### Hooks

`<route>` is the door's name, or its path without the first slash. `X-Signature-256: sha256=<hex>` is the HMAC-SHA256 of the body under the door's first key. It is checked before the body is read, and a wrong one, a missing one and a key this node lacks are all a 401. The record is the body's `id`, or else the `X-Event-Id` header. With that header the same event is done once. The caller is `CallerHook`, so the policy has to permit the move.

### The stream

Each move is `event: move` with `data: {"app","record","id","move","status","seq"}`. A watcher hears only of records they may read something of, and `status` is null if they may not read that. Moves of this node come at once. For those of other nodes the index is read every half second, so of several quick moves of one record only the last may come. The stream ends when the token it came with does, and when the automaton is retired. It does not say what was missed while nobody was connected: read the list again after connecting.

## How it holds together

- A move writes its row, its event, its timers, its effects and its `req_id` in one SQLite transaction. The answer leaves once the change file is in the store and the lease is still held.
- Calls through doors, messages to other records and intents are saved with the move that asks for them, each with a timer. They leave after the commit and are sent again until an answer commits, so a node that dies in between loses none.
- `apps/<app>/current.json` is the one conditional write that deploys a version. Every node reads it before each run, so a record held by one node follows a version deployed on another.
- Retiring is one conditional write of the same file. A record that another node holds finds out at its next run, and then drops its timers and effects in one commit. The source and the records stay in the store, and the name is not used again.
- `apps/<app>/index/<Record>.json` holds every record of a type as its last move left it, so a list is one read. It is written after a move's commit is stored and before its answer leaves. If a node dies in between, another finds the lease that ran out within about half a minute, loads the record and puts the index right.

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
| `pkg/serve` | 42 tests pass, 0 lint findings, no `unsafe` |

## Limits

- **Without `TEMPER_JWT_SECRET` nobody is authenticated.** The caller headers are believed, so the node needs something in front that sets them. Nodes listen on 127.0.0.1 unless `--bind` says otherwise.
- `GET /health`, the sheet and `openapi.json` ask for no caller. They show the types, the policy and the names of keys, and no record. The page at `/` names its caller in headers, so with a token secret it shows no record either.
- Any valid token can deploy a new automaton. Tokens are HS256 only, so whoever can check one can make one, and one can't be taken back before its `exp`.
- `X-Event-Id` is not signed. Someone who holds a signed request can send it again under another event id, so a hook's move should be one that does no harm twice, or take its `id` from the body.
- One store is one tenant's. The tenant in `DELETE /tenants/<tenant>/apps/<app>` is not checked.
- Every move writes the whole index of its record type again, so a move costs more as a type gets more records.
- **No TLS and no name lookup.** A door declared as `https`, or by a host name, needs a `--door-override` to an `http` IP address.
- **Modules are not run.** A `RunModule` goes to its refused path. A door's middleware (`door_auth` in `watchloop`) is skipped, and its keys go as plain headers, `X-Key-probe-token` for `probe_token`.
- A key given with `--vault-key` can be read in the process list, and one in a vault file can't. Neither is in a log, a record or an answer.
- Proofs cover the sampled callers, times and inputs. A rule that still breaks at run time refuses the move.
- The event hash covers the move, statuses, cause and time. It does not cover the caller or the row, so a change to those alone is not found.
- The SMT proof (`temper_admit.verify_smt`, a library call that `admit` does not make) is not told of lists, sets or maps. It answers `Unknown` for a rule that reads one, and for a rule that needs a guard on one. It still proves the rules on numbers and times of the same record.
- The walk tries small collections as inputs: none, one item and two.
- A door may be called more than once for one effect, with the same `Idempotency-Key` each time if it `honours_keys`. A door with `at_most_once` is not called again: the outcome is unknown.
- An answer that comes late can be taken by a later check that waits for the same move. The automaton has to tell them apart if that matters.
- Nodes do not pass requests on. The one that lacks the lease answers 503 with the holder's name, and a client has to go there.
- A node holds `lease_ms / 60` records at once, 25 at 1,500 ms. The one used least recently gives up its place.
- The store is a directory with `flock` and `rename`, for processes on one machine. Its files start with a version line, so `v1.qnt` there is not plain Quint.
- Events and `req_id`s are kept for ever, and reading a log reads all of it. Admission runs on the serving thread, so an automaton that takes longer than a lease to check would cost the node its leases.
