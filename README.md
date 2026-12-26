# temper-blood

A Blood-native implementation of Temper: a governed state machine for each kind of record, checked before it is deployed and kept in SQL. It is all Blood `v0.0.20`: the checker is `vendor/verify`, and the drivers are `vendor/bsqlite` for SQLite and `vendor/pg` for Postgres.

What Temper deploys is an **automaton**: record types, their moves, the policy that says who may make them, and the doors, timers and modules they use, in one file of Blood or Quint. An automaton has a schema of its own in Postgres, or a file of its own in SQLite, with a typed table for each record type.

## Packages

- `pkg/ir` — Immutable Temper IR, value model, bundle digest, and optimistic evolution compatibility checks.
- `pkg/parse` — Direct parsers of Blood (`.blood`) and Quint (`.qnt`) automatons and their lowering to IR (no `// temper:generated` text-pasting), and the static type checker.
- `pkg/policy` — Default-deny Cedar-style policy evaluator (`Permit` / `Forbid`), with Dogwood-style clauses on what was done before, the same policy for one caller as a SQL `WHERE`, and sealed door non-disclosure boundary.
- `pkg/step` — Deterministic guard/apply evaluator, follow-ons, and hash-chained per-record event log.
- `pkg/admit` — Millisecond admission using Blood's `pkg/verify` BFS directly over `temper_step` + Policy & Proof Sheet output.
- `pkg/remote` — An HTTP client over TLS 1.3, for doors.
- `pkg/modules` — Runs an automaton's WebAssembly modules outside the node, and signs and checks requests without one.
- `pkg/sqldb` — Keeps automatons and their records in Postgres or SQLite: the tables of a version and the `ALTER TABLE`s to the next, moves as transactions, lists as SQL, the registry of automatons, and the timers and effects that nodes share out.
- `pkg/serve` — The `temper-blood` command: checks an automaton, and serves automatons over HTTP from any number of nodes that share one database.
- `pkg/gateway` — The `temper-blood-gateway` command: serves automatons' UIs to browsers, signs guests in and passes records on over WebSockets.

## Quickstart

Needs Blood `v0.0.20` on the `PATH`. The demo also needs `curl`, `python3` and ports 18001, 18002 and 18080.

```sh
blood build pkg/serve --release -o /tmp/temper-blood

# Check an automaton: its policy and proofs (exit 0), or the run that breaks a rule (exit 1)
/tmp/temper-blood admit fixtures/watchloop.qnt
/tmp/temper-blood admit fixtures/order.blood

# The same, and then have cvc5 prove each rule for every value, not only the sampled ones, and Carcara check the proofs
/tmp/temper-blood admit --smt fixtures/watchloop.qnt

# Work the certificates out again, and then have the solver lie in each way there is. And have Lean prove the rewrites
node scripts/verify_proof_certificates.mjs /tmp/temper-blood
node scripts/prove_rules.mjs

# Run watchloop.qnt on two nodes, kill -9 one, trip the breaker, evolve it to version 2
bash scripts/demo_watchloop.sh /tmp/temper-blood
```

By hand:

```sh
mkdir -p /tmp/tb && (umask 077; echo 'probe_token=some-key' > /tmp/tb/vault)
/tmp/temper-blood serve --node n1 --port 18001 --sql-dir /tmp/tb/sql \
  --door-override target_health=http://127.0.0.1:18080 --vault-file /tmp/tb/vault &

curl -X POST --data-binary @fixtures/watchloop.qnt http://127.0.0.1:18001/automatons
curl -X POST -H 'X-Caller-Role: owner' -H 'X-Caller-Person: ada' \
  -d '{"title":"api","budget":100,"max_retries":2,"req_id":"c1"}' \
  http://127.0.0.1:18001/automatons/watchloop/Probe/p1/create
curl -H 'X-Caller-Person: ada' http://127.0.0.1:18001/automatons/watchloop/Probe/p1/events
```

Start a second node with another `--node` and `--port`, and the same database, doors and keys. Either one answers any request.

`admit --smt` uses the first `cvc5` and the first `carcara` on the `PATH`. It exits 1 if the solver finds values that break a rule or if Carcara rejects a proof, and 2 if there is no solver. A rule the solver can't decide is printed as not proved and is no failure.

A solver's `unsat` is not believed. cvc5 has to write its proof down in the [Alethe](https://verit.gitlabpages.uliege.be/alethe/specification.pdf) format, and [Carcara](https://github.com/ufmg-smite/carcara), which shares no code with it, checks each step against the question that was asked. Only its `valid` makes a rule proved. The sheet then names the checker, its time and the SHA-256 of the certificate:

```
Unbounded SMT Proved for all values on 9 moves by cvc5 in 101 ms: within_budget. Spent budget never drops below zero or exceeds the hard ceiling.
  Checked by carcara 1.2.0 in 68 ms, certificate sha256 2d8e459effa09cdaf15f85b57209ce5774861c185a3034c52152e58feb8e0d67
```

`--keep-proofs <new dir>` leaves what that is the digest of: for each rule a `SHA256SUMS` over its questions (`.smt2`), their proofs (`.alethe`) and the rewrites (`rules.eo`). Anybody can check them without this program: `carcara check --rare-file rules.eo <move>.alethe <move>.smt2`.

What is left to trust is Carcara, the translation of the automaton into questions (`pkg/admit/smt_encode.blood`), and that asking about each move is enough. Carcara takes the 74 rewrites of `pkg/admit/proof_rules.blood` for true, so `scripts/prove_rules.mjs` has Lean 4 prove them. A proof with a step that Carcara can't check (it says `holey`), or with another rewrite, proves nothing: the rule is printed as not proved. So is every rule without a `carcara`, and with a `z3` in place of `cvc5`, which gives no proof in that format and only finds what breaks a rule.

It was made with cvc5 1.5.0 (`cvc5-macOS-arm64-static.zip` of its releases) and Carcara 1.2.0 (`cargo install --git https://github.com/ufmg-smite/carcara --tag carcara-1.2.0 carcara`).

With `--smt-on-admit` a node asks that solver about each automaton and each new version before it deploys it. The answer says in `unbounded` what was proved of each rule. One that some values break is a 422 with the code `SmtCounterexample` and those values, and it is not deployed. So is one with a proof that Carcara rejects, with the code `SmtProofRejected`. A rule that is proved has a `certificate` there. A node doesn't start with it unless `cvc5` and `carcara` are on the `PATH`, and if they can't be run later on it is a 503. The solver may take any message at any time with any values, also ones that nothing in the automaton sends, so it refuses more than the walk does.

### Where records are kept

| Flag | Database |
| --- | --- |
| `--postgres-url postgres://<user>[:<password>]@<host>[:<port>]/<database>[?sslmode=disable]`, or `TEMPER_PG_URL` | Postgres, for nodes anywhere. Each automaton is a schema `app_<name>`, and the registry is `public.__temper_automatons` |
| `--sql-dir <dir>` | SQLite, for nodes on one machine. Each automaton is a file `<dir>/<name>.db`, and the registry is `<dir>/_registry.db` |
| `--data <dir>` | The same as `--sql-dir <dir>/sql` |

A node takes one of these. A flag comes before `TEMPER_PG_URL`. Others on the machine can read a flag, so a URL with a password is better in the variable.

```sh
export TEMPER_PG_URL='postgres://temper:<password>@db.example.com/temper'
/tmp/temper-blood serve --node n1 --port 18001 --vault-file /tmp/tb/vault
```

### Doors and modules

- A door goes to the address it declares, over `http` or `https`. `--egress-override <door>=http[s]://<host>[:<port>]` sends it elsewhere. `--door-override` is the same flag. An automaton may call its doors `doors` or `integrations`.
- `--wasm-dir <dir>` runs `<dir>/<module>.wasm` with `node tools/wasm_runner.mjs`, a process for each run. That path is relative to where the node starts. `--module-runner-cmd <path>` names another program.
- `--module-runner-url http://127.0.0.1:<port>/run` uses a runner that stays up: `node tools/wasm_runner.mjs --serve 127.0.0.1:<port> <dir>`.
- A `RunModule` hands the module its input, and the module's output is what the `applied` move takes its inputs from. A module that fails goes to `failed`.
- A door's `middleware` signs its requests, with the keys that door names and no others. The path it gives back has to stay under the door's `path_prefix`.
- Without a runner a `RunModule` fails. Signing and checking are then done by the node itself, whatever the module would have done: each key in `X-Key-<name>`, and an HMAC-SHA256 of the method, the path and the body in `X-Temper-Signature`.
- 16 calls, 4 modules, 4 webhook notices and 1 build are under way at once, and the rest wait their turn. They never hold up another request.
- A door may have `params`, a list of `{ name, value }` that its middleware is told in the clear. A node that checks by itself knows `header`, `prefix` and `digest`.
- A module may come as Blood source. Its declaration then says `source_hash: "@<name>.blood"`, and the source comes with the automaton: as `modules` in the body of `POST /automatons`, or in `<name>.blood` beside the automaton for `temper-blood admit`. The automaton is bound to the hash of that source. The source is one file:

  ```
  namespace module

  /// `envelope` and the answer are the JSON that `pkg/modules/protocol.blood` describes.
  pub fn call(envelope: str) -> str { .. }
  ```

  `--blood-bin <path>` or `BLOOD_BIN` names the `blood` that builds it into `--wasm-dir`, before the automaton is deployed. A source that does not compile, or that asks for files, the network or a clock, is a 422 with the compiler's words. Another node builds it when it first runs it. Building needs a `clang` and a `wasm-ld` that know wasm32, which `BLOOD_CC` and `BLOOD_WASM_LD` can name. A node without `--blood-bin` keeps the source and does not build it.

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

## Automatons in Blood

`fixtures/counter.blood`, `fixtures/order.blood` and `fixtures/caller.blood` are whole automatons in this form. It is read into the same automaton as Quint is, and checked and served alike.

```
app counter {
    roles: ["owner"]

    record Counter {
        status CounterStatus { Active, Locked }
        value: int
        move create() from FirstMove -> Active { set value = 0 }
        move add(by: int) from [Active] {
            guard by > 0 else "Add at least one."
            set value = self.value + by
        }
        invariant not_negative "The value is never negative." { self.value >= 0 }
    }
    policy {
        permit role("owner") on app propose
        permit role("owner") on app deploy
        permit person on Counter read *
        permit person on Counter move [create, add]
    }
}
```

`order.blood` also has a predicate, a timer, indexed fields and moves for the owner of a record alone. `caller.blood` has the doors, a route and the modules.

## Policies that look back

A statement may also ask what was done before, in the way Dogwood adds the past to Cedar. A statement without such a clause means what it always did, and its automaton keeps its bundle hash.

```
policy {
    permit person on Refund move [ask, agree]
    permit agent on Refund move [pay] when temporal once(agree, same_record, within 10m)
    forbid agent on Refund move [pay] when temporal count(Refund.pay, same_caller, within 5m) >= 5
    forbid agent on app deploy when temporal count(evolve, same_caller, within 10m) >= 3
}
```

| In Blood | In Quint | Holds if |
| --- | --- | --- |
| `once(agree, same_record, within 10m)` | `Once({ move: "agree", same_record: true, within: minutes(10) })` | the move was made |
| `since(freeze, thaw, same_record)` | `Since({ trigger: "freeze", reset: "thaw", same_record: true })` | `freeze` was made, and no `thaw` after it |
| `previous(agree, same_record)` | `Previous({ move: "agree", same_record: true })` | it was the very last move |
| `count(Refund.pay, same_caller, within 5m) >= 5` | `CountAtLeast({ record: "Refund", move: "pay", same_caller: true, within: minutes(5), limit: 5 })` | it was made that often in that time |
| `not`, `and`, `or`, `( )` | `Not(..)`, `And(.., ..)`, `Or(.., ..)` | |

- `when temporal` has to hold and `unless temporal` must not, or the statement does not count. In Quint they are the members `when_temporal` and `unless_temporal`. With no past, a permit that asks for one permits nothing, and a forbid that asks for one forbids nothing.
- `evolve` is a new version of the automaton, and `*` is any move. Clauses are only about the past, and only on moves and on changes of the automaton: one on a read is refused.
- The log is read in the transaction that makes the move, under a lock. In SQLite every move of an automaton waits its turn anyway. In Postgres a move that some rule looks back for waits for the others of that kind, and any other move does not. So calls at the same time can't get past a cap.

**Rules on a running automaton.** Whoever may deploy the automaton or set its standing policy can put a rule on it and take it off, with no new version. Such a rule only forbids and has to have a clause. It holds from the next move on, on every node, and stays through new versions. An agent that a rule is about can't take it off, whatever roles it has. A person whom the policy lets do so can, also where the rule is about them.

```sh
curl -X POST -H 'X-Caller-Role: owner' -H 'X-Caller-Person: ada' \
  -d '{"id":"tick-cap","statement":"forbid person on Probe move [tick_check] when temporal count(Probe.tick_check, same_caller, within 5m) >= 5"}' \
  http://127.0.0.1:18001/automatons/watchloop/policies/temporal
curl -X DELETE -H 'X-Caller-Role: owner' -H 'X-Caller-Person: ada' \
  http://127.0.0.1:18001/automatons/watchloop/policies/temporal/tick-cap
```

## The language

`pkg/parse/testdata/arena.qnt` uses what this part describes.

- **How a move starts.** `FirstMove` makes a record, and `Statuses([..])` moves one that is in one of these. `Imported` makes a record out of another place's: `created` and `updated` come from its inputs `first_at` and `last_at`, if it has them. `Opening([..])` moves a record in one of these, or one that isn't there yet, which it finds as the module's `initial`.
- **Types.** `Opt[T]` is `Option[T]`. A sum may begin with `|`, and each of its cases may carry something: `Human(User) | Bot`. `Millis` is an `int`, and `milliseconds`, `seconds` and `minutes` make one. `other::Name` is a type, a case, a constant or a helper of an imported module.
- **Expressions.** Constants, `val` in a block, `match`, helpers of your own (with type parameters too), and `map`, `filter`, `exists`, `forall`, `fold` and `mapBy` with a lambda. A helper can't call itself.
- **Names for callers.** `wire_names` gives a move the name it has over HTTP. `openapi.json` shows that one, and the move's own name works too. The log has the move's own name.
- **Timers** wait a set time, `WaitFor(seconds(5))`, or one the record gives, `WaitFromRecord` with `<timer>_wait(t)`.
- **Schedules** are timers too: `CronAt({ schedule: "30 2 * * *", zone: "UTC" })`. The five fields are the minute, hour, day of the month, month and day of the week. Each is `*`, a number, a range `1-5`, a step `*/15`, or several with commas. If both days are given, either will do. The zone is `UTC`, because the kernel knows no other. It fires each time until the record leaves its status or cancels it. Times that passed while no node was up fire once.
- **Records inside records.** A field may be a record type of its own. `{ ...t.spot, name: "x" }` changes a part of it, and in JSON it is an object with exactly its members.
- **Making records.** `Make({ record, id, msg, paths })` sends a move that makes a record. `MakeIfMissing` leaves one that is there as it is. `minted_id(c)` is a new id, which starts with `~`, and no caller may make a record with an id like that. `own_id(c)` is the record's own.
- **Routes.** A `RouteDoor` may have `moves`, each with what the request has to say (a header, or a place in the JSON body like `/payload/id`), the record's id and the inputs. The first that fits is made, and a request that fits none is a 200 that changes nothing. `event_id` says where the event's name is, so that one event counts once.
- **Files.** A field of the type `Blob` or `Option[Blob]` is a file, which goes in and out by `$value` below.
- **Sums in JSON.** A case that carries nothing is `"Bot"`, and one that carries something is `{"Human":"u1"}`.
- **What an automaton does by itself** (a timer, a message, the answer to an effect) is done as whoever set it off. The policy has to permit that caller or the automaton itself, and a `Forbid` for either one stops it. If an effect's answer may go on to several moves, the first whose guard holds is made.
- **The stream** is for anyone, unless a statement names `ReadsOfApp(AppEventStream)`. Then it is for whom the policy permits.

A record's own walk lets a message, a timer or an answer come at any time and say anything. If a rule breaks that way, it is looked for again in the runs where something in the automaton set off every move. Only a run like that refuses the automaton. Without one the sheet says `Real runs only` and names what would break the rule, and the server still refuses any move that breaks it.

Admission stops at 4,096 states, runs of 12 moves, 60,000 tries or 50,000,000 steps of expressions for each record type, whichever comes first, and the sheet says which. If half of a bound is used up and a status or a move hasn't been reached, the walk goes round the statuses until it has been. One guard or rule that takes more than 10,000,000 steps is a fault, and the automaton is refused.

A rule counts as proved only if it was checked on something. If no input that was tried opens a record, the sheet says `UNREACHED` and `NOT CHECKED` for each rule, the answer to a deploy says `"unreached":true`, and an advisory says why. The automaton is still admitted, so look for it. `admit --smt` tells more about its rules, but a guard that nothing can pass keeps every rule.

## HTTP

| Request | Answer |
| --- | --- |
| `GET /status` | `{"ok","node","backend","automatons"}`. `backend` is `postgres` or `sqlite`, and each automaton has its `version` and `surface_version` |
| `GET /health` | This node and the automatons in the database, as `automatons` and once more as `apps` |
| `POST /automatons` | The automaton as text, in Blood or Quint, or `{"source","modules"}`, where `modules` is `{"<name>.blood":"<source>"}` and may be left out. 200 with the proofs, 422 with the counterexample, 409 if another automaton has the name |
| `POST /automatons/<name>/evolve` | `{"base_version","source","modules"}`. A module's source that is not sent again stays. 200, 409 for a stale base, 422, or 403 unless the caller may both propose and deploy |
| `GET /automatons/<name>/sheet` or `/$sheet` | The policy and proof sheet as text, with a state diagram for each record type. `/$sheet` with `Accept: application/json` gives `{"lines":[..]}` |
| `GET /automatons/<name>/openapi.json` | The automaton as OpenAPI 3.1: its records, its moves with their inputs, and which doors read which keys |
| `GET /automatons/<name>/stream` | The automaton's moves as server-sent events, for as long as the connection stands |
| `POST /automatons/<name>/surface` | The automaton's page, as it is. 200 with its `surface_version`, or 403 unless the caller may deploy the automaton |
| `GET /automatons/<name>/surface` | That page, with its version in `X-Temper-Surface-Version`. 404 if there is none |
| `GET /automatons/<name>/policies/temporal` | The rules put on the running automaton, each with who asked for it and what it means in words. 403 unless the caller may change them |
| `POST /automatons/<name>/policies/temporal` | `{"statement","id"}`, where `id` may be left out. 200 with the rule, 400 for one that is not such a rule, or 403 |
| `DELETE /automatons/<name>/policies/temporal/<id>` | Take the rule off. 200, 403 or 404 |
| `DELETE /automatons/<name>` or `/tenants/<tenant>/automatons/<name>` | Retire the automaton for good. 403 unless the caller may delete it. After it, every request for the automaton is a 410 |
| `POST /automatons/<name>/<record>/<id>/<move>` | The move's inputs, with an optional `req_id`. 200, 400 with the automaton's own refusal, 403, 404, or 503 while the database can't be reached |
| `GET /automatons/<name>/<record>/<id>` | The fields this caller may read |
| `GET /automatons/<name>/<record>/<id>/events` | The log, and whether its hash chain holds |
| `GET /automatons/<name>/<Record>` | `{"rows":[{"id","fields"}],"next","count"}`, of what this caller may read |
| `GET /automatons/<name>/<Record>('<id>')` | `{"id","fields"}`. The fields have `created` and `updated` among them, in milliseconds |
| `POST /automatons/<name>/<Record>('<id>')/App.<move>` | The move's inputs. An `Idempotency-Key` header does what `req_id` does, and comes before it |
| `PUT /automatons/<name>/<Record>('<id>')/$value` | The bytes of the record's file, as they are. It makes the one move that takes a file |
| `GET /automatons/<name>/<Record>('<id>')/$value` | Those bytes, for a caller who may read the field. With `Range: bytes=<from>-<to>` a part of them, as a 206 |
| `POST /automatons/<name>/webhooks` | `{"url","secret_key","records"}`. Have an address hear of the automaton's moves |
| `GET /automatons/<name>/webhooks`, `DELETE /automatons/<name>/webhooks/<id>` | The addresses, and an end to one |
| `POST /hooks/<name>/<route>` | Make the move of a `RouteDoor`, for a request whose signature holds |

`/apps` is the same as `/automatons` in every path. Clients that know the older word go on working, and answers still call the automaton's name `app`.

Each path that starts with `/automatons` also works after `/tenants/<tenant>`. An automaton deployed that way is that tenant's, and under another tenant's path it is a 404, whatever is asked of it. So is one that was deployed for no tenant. A path without a tenant reaches every automaton, and the policy says who may do what there. A name is one automaton's in the whole database.

The `<Record>` paths are UniKon's, and also work with `tdata/` before the record type. Without it, a list needs a record type that starts with a capital.

A refusal is `{"ok":false,"code","names","why","reason","retryable","would_pass"}`. `why` and `reason` are the same sentence. `names` is the move, field or rule it is about. The code is `PlaceRefused` (with the statuses that would do in `would_pass`), `GuardRefused`, `RuleRefused`, `InputRefused`, `PolicyDenied`, `Unauthorized`, `NotFound`, `Conflict`, `Gone` or `Unavailable`.

### Lists

- `$top` is 1 to 200, and 50 if it is left out.
- `$filter` compares a plain field with a value, as `field eq 'text'` or `spent gt 10`, or with `null` by `eq` and `ne`. It takes `eq`, `ne`, `gt`, `ge`, `lt` and `le`, and `and`, `or` and brackets. `status` stands for the status field, and `id`, `created` and `updated` work too. A quote in a text is written twice. A value of another type than the field's is a 400. A field the caller may not read matches nothing.
- `$orderby` is any of these fields, with `asc` (as it is without) or `desc`, and commas between several. Without it a list is in the order the records were made.
- An optional field can be compared by `eq` and `ne` alone, and a list can't be sorted by it.
- `$skip` leaves out so many records.
- `next` is a query for the page after, `?$skiptoken=<cursor>`. Send it with the same `$orderby`. `$cursor` takes it too, whole or only the cursor.
- `$select` names the fields to show. Any other option is a 400.

### Callers

Set `TEMPER_JWT_SECRET`, or `TEMPER_JWT_ES256_PUBLIC_KEY` for tokens signed with ES256, and a caller is who their `Authorization: Bearer <jwt>` says, and no one else. The token has an `exp`, which holds to the second. `sub` is the person, `agent` and `agent_kind` the agent, and `roles` and `groups` are lists. With `TEMPER_JWT_AUDIENCE` it also has to name that audience in `aud`, and with `--jwt-issuer` or `TEMPER_JWT_ISSUER` that issuer in `iss`. A request with no token is anonymous, one with a bad token is a 401, and deploying a new automaton needs a token.

Without either the caller is named by `X-Caller-Role` and `X-Caller-Group` (several with commas), `X-Caller-Person`, `X-Caller-Agent` and `X-Caller-Agent-Kind`, and these are believed. With none of them the caller is anonymous.

**An agent's cap.** `allowed_roles`, `hired_roles` or `only_roles` in a token is a list of roles, and that caller is then allowed nothing but by these. With several, a role has to be in each. A statement for a group, a person or anyone at all does not permit them. An empty list allows nothing. `"only_roles": "all"` caps nothing.

**Two readers at once.** With `X-Temper-Also-Authorize`, a read of a record, a list, a log or a file shows only what both callers may read, and is a 403 if that is nothing. With any other request than a `GET` it is a 400. Where callers have tokens the header takes a token, or several with commas between. Elsewhere it takes a JSON object with a token's claims, or `person=kim; group=staff`.

`TEMPER_AUTH_TOKEN` is one bearer token for the whole node. Every request but a `GET` has to bring it, or a caller's token if there is a key to check those with.

### Keys

`--vault-file <path>` or `TEMPER_VAULT_FILE` names a file of `KEY=VALUE` lines. It has to be a file that only its owner can read (mode 600), or the node does not start. `--vault-key` gives one key on the command line and wins over the file.

### Hooks

`<route>` is the door's name, or its path without the first slash. Its `middleware` checks the request with the route's keys, before anything reads the body, and its `inputs_json` is what the move takes its inputs from. A request it does not believe is a 401, and so is one to a route whose key this node lacks. A module that fails is a 502. One that is too slow, or has no runner to run it, is a 503.

Without a runner the node checks by itself. It takes `X-Temper-Signature: sha256=<hex>`, or `X-Signature-256: sha256=<hex>` with the HMAC-SHA256 of the body alone, as GitHub signs it. Any of the route's keys will do.

The record is the body's `id`, or else the `X-Event-Id` header. With that header the same event is done once. The caller is `CallerHook`, so the policy has to permit the move.

### Files

A file is at most 8 MiB, and is kept in the automaton's own table `__blobs`. The record's field holds its SHA-256 in hex. A `PUT` with `Repr-Digest: sha-256=:<base64>:` is a 400 if the bytes are others, and nothing is kept of it. The answer to a `GET` has the same header. Earlier files of a record stay in the database. A record type with no `Blob` field, or with more than one, has no such path.

### Webhooks

Whoever may deploy the automaton may name an address. `secret_key` is the name of a key in the node's vault, not the key, and `records` is every type if it is left out. For each move the address gets a `POST` with the move and what the one who named it may read of the record, `X-Temper-Event-Id`, and `X-Temper-Signature: sha256=<hex>`, the HMAC-SHA256 of the body.

Any 2xx is an answer. Otherwise it is sent again after a second, then after twice as long each time and an hour at most, and is given up after a day. An address can get the same event twice, and knows it by its `event_id`.

A notice is saved with its move and leaves after the commit, so it is sent although the node that made the move is gone.

### The stream

Each move is `event: move` with `data: {"app","record","id","move","status","seq"}`. A watcher hears only of records they may read something of, and `status` is null if they may not read that. Moves of this node come at once. So do those of other nodes in Postgres, and in SQLite they come within half a second. Every move comes, also when several are quick. The stream ends when the token it came with does, and when the automaton is retired. It does not say what was missed while nobody was connected: read the list again after connecting.

## How it holds together

- A move is one transaction. It locks the record's row, checks the move, and writes the row, the event, the timers, the effects and the `req_id`. The answer leaves after the commit. Two nodes that move one record wait for each other in the database, so no node owns a record and any node can answer.
- Calls through doors, messages to other records and intents are saved with the move that asks for them. They leave after the commit, and what the answer does is a move too. A node takes a due timer or an effect for itself in the database (`FOR UPDATE SKIP LOCKED` in Postgres), so no two nodes do the same one. If the node dies its claim runs out, and another node takes it over.
- The registry holds each automaton's version, its Quint text and whether it is retired. Each request asks it, so a version deployed on one node is the one every node answers with. A node that still had the version before finds out inside its transaction and starts again.
- What was proved of an automaton is kept beside its source in the registry (`admitted_json`). Another node checks that the source is the one that was proved, and its policy and types, and does not take the walk again. A row from before that has it proved once more, by the first node that needs it.
- Admission and building modules run on workers, two at a time, and the node answers other requests meanwhile. A client that hangs up before its automaton is judged gets nothing deployed.
- A new version changes the tables with `ALTER TABLE ... ADD COLUMN` in the transaction that deploys it.
- Retiring marks the automaton in the registry. Its tables and its source stay, and the name is not used again.
- A read may wait for a record to come to a position, with `x-temper-min-position`. A move on this node wakes it at once.
- In Postgres each move tells the other nodes with `pg_notify('temper_events', '<app>:<record>:<id>:<seq>')` in its own transaction, and each deploy and each page with `temper_evolved`. A node listens on one more connection. What waits for a word also looks for itself once a second, in case one was lost. While a node can't listen, and in SQLite, it asks every 25 ms for a read that waits and every 500 ms for a stream.

## Measured

On an Apple laptop, 25 December 2026, release build. These are single runs, not a benchmark.

| What | Result |
| --- | --- |
| Admission of `watchloop.qnt` | 564 states, 1,488 transitions, 3.0 to 3.4 ms |
| Admission of `bloody_temper.qnt` | 471 states and 18,354 transitions over two records, 40 ms |
| Admission of `dispatch_queue.qnt` | 1,810 states, 6,531 transitions, 42 ms |
| Admission of an automaton of 3 record types, 12 statuses and 25 moves in the largest, with 14 invariants and 6 step rules | 2,656 states, 30,575 transitions, 0.64 to 0.78 s. Bounded: it stops at 60,000 tries |
| Version 2 of `watchloop` in the demo | 1,128 states, 3,672 transitions, 5.5 to 19 ms |
| `kill -9` to the other node's call to the target | about 5 s. The timer was itself due 5 s after the last check |
| The whole demo | 31 s |
| A hook checked by a WebAssembly module | 33 ms with a runner that stays up, 84 ms with a process for each run |
| Admission of `counter.blood` and of `order.blood` | 0.2 ms and 1.9 ms |
| `admit --smt` of `watchloop.qnt`, 3 rules on 9 moves each, median of 15 | 447 ms with proofs that are checked, 92 ms when `unsat` was believed |
| Admission of an automaton of 18 record types and 4,019 lines | 8.0 to 8.7 s. Bounded for the larger records |
| Deploying an automaton with one small Blood module | 0.5 to 1.1 s, nearly all of it the compiler. Other requests took 3 to 30 ms meanwhile |
| The same automaton's first answer from another node, which reads what was proved | A node with it and two more starts in 0.15 to 0.22 s. With nothing written down that takes 8.3 to 8.7 s |
| Moves and reads of another automaton on the same node while that one is judged | median 0.86 and 0.59 ms, at most 62 ms |
| A read that waits on one node for a move on another, in Postgres | 1.1 and 2.1 ms after the mover has its answer in two runs of 200, at most 11 ms |
| All packages | 530 tests pass, 0 lint findings, no `unsafe` |

How long one request takes over HTTP, for a `GameRoom` of the Castle Siege automaton, in milliseconds as median / 95th percentile. Each row is 100 to 1,000 requests of one run. Other runs of the same rows came out up to three times faster or slower, but for the moves in SQLite.

| What | SQLite | Postgres 16 on the same machine | Postgres with `fsync_writethrough` |
| --- | --- | --- | --- |
| Read a record at rest | 0.27 / 0.64 | 0.35 / 0.38 | 0.42 |
| Move | 21.6 / 27.5 | 0.71 / 0.94 | 6.00 / 7.26 |
| Read right after a move | 1.36 / 1.99 | 0.40 / 0.43 | 0.87 |
| Read while another client moves | 20.9 / 45.6 | 0.96 / 1.21 | 9.64 / 11.69 |
| List | 0.38 / 0.76 | 0.30 / 0.34 | |

The disk sets the pace of a move. A real flush of this drive takes about 4 ms, and a move in SQLite takes several. Postgres on macOS does not flush the drive's own cache unless it is told to with `wal_sync_method = fsync_writethrough`, so its 0.71 ms would not all survive a power cut and the last column would.

## Limits

- **Without `TEMPER_JWT_SECRET` or `TEMPER_JWT_ES256_PUBLIC_KEY` nobody is authenticated.** The caller headers are believed, so the node needs something in front that sets them. Nodes listen on 127.0.0.1 unless `--bind` says otherwise.
- `GET /health`, the sheet and `openapi.json` ask for no caller. They show the types, the policy and the names of keys, and no record. The page at `/` names its caller in headers, so where tokens are asked for it shows no record either.
- Any valid token can deploy a new automaton. Whoever can check an HS256 token can make one, which is not so for ES256. A token can't be taken back before its `exp`.
- `X-Event-Id` is not signed. Someone who holds a signed request can send it again under another event id, so a hook's move should be one that does no harm twice, or take its `id` from the body.
- Tenants share the names of automatons and the keys of the node. A token does not say whose tenant its caller is: the policy of each automaton has to.
- **A node does one thing at a time.** It talks to its database on the thread that serves requests, so a slow query holds up every request of that node. More nodes on one Postgres share the work.
- A statement in Postgres is given up after `--pg-timeout-ms`, 5 seconds if it is not given, and the request is a 503. A server that has vanished without closing its connection is given up a second later. Until then that node answers nobody.
- Postgres commits transactions that notify one after the other, so the moves of all automatons in one database queue for a moment at their commit.
- Whoever can write to the registry's table can write down a proof that nobody made. The source, its policy and its types are still checked.
- Every move of an automaton in SQLite waits for the one before it, whichever records they are on.
- Nodes' clocks should agree. One that is more than 5 seconds behind can make moves that the streams of other nodes miss, and it does timers late.
- A node that can't reach its database when it starts exits. Something has to start it again.
- TLS is 1.3 only, and the server's certificate has to lead to one of the system's roots. A target that speaks only 1.2 can't be called.
- A door goes wherever its automaton says, private addresses included. Whoever may deploy can reach what the node can reach.
- Looking up a name can't be cut short. It holds one of the 16 workers for as long as the system takes, and nothing else.
- Modules run outside the node. `tools/wasm_runner.mjs` gives them no clock, files or network, and needs `node`. A module gets 10 seconds, with the time it waits for its turn.
- If a module's `source_hash` is not the start of its file's BLAKE3, it does not run.
- A key given with `--vault-key` can be read in the process list, and one in a vault file can't. Neither is in a log, a record or an answer. If a door's answer or a hook's inputs repeat a key they were given, nothing of them is kept. That finds the key as it is, and not one that a door or a module has changed first.
- Proofs cover the sampled callers, times and inputs. A rule that still breaks at run time refuses the move.
- The event hash covers the move, statuses, cause and time. It does not cover the caller or the row, so a change to those alone is not found.
- The SMT proof is made by `admit --smt`, and by a node with `--smt-on-admit`. The node answers other requests while the solver works. The solver is not told of lists, sets or maps. It answers `Unknown` for a rule that reads one, and for a rule that needs a guard on one. It still proves the rules on numbers and times of the same record.
- Carcara can't check what cvc5 1.5.0 says of some things, and a rule that needs them is not proved: that a text's length is never below zero, the order of texts, `%`, and a division by a field or an input. A node gives a certificate's digest and keeps no proofs.
- Numbers are tried as the automaton's conditions name them and next to them, and texts as long as they ask, up to 4,096 characters. A guard that works out a number first, as in `cents / 100 >= 5`, may let none of them through.
- The walk tries small collections as inputs: none, one item and two. A record type with many inputs or states is walked in part, and the sheet then says `Bounded`: its rules held on what was reached, which is no proof for the rest.
- A door may be called more than once for one effect, with the same `Idempotency-Key` each time if it `honours_keys`. A door with `at_most_once` is not called again: the outcome is unknown.
- An answer that comes late can be taken by a later check that waits for the same move. The automaton has to tell them apart if that matters.
- Events and `req_id`s are kept for ever, and reading a log reads all of it.
- Files go through the serving thread too, which is why they are small.
- A webhook goes on with the roles its owner had when they named it. Delete it when they lose them. It may name a private address, as a door may.
- A module that comes as source gets and gives JSON as text. What it gives is checked when it runs, and not when it is deployed. Tests in its source are not run.
- `--module-runner-url` does not build modules: its runner has a directory of its own.
- Anyone may `GET` a surface. A page that is not for everyone should not hold what is private, and read it from the records instead.
