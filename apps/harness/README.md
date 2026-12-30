# `temper-blood-harness`

A standalone, domain-agnostic persistent agent and watch harness built in pure Blood on top of `temper-blood`.

## Architecture

The harness separates **formally verified S0 governance** (`fixtures/agent_harness.blood`) from **domain integrations** (`adapter.blood` + `sql.blood` + config-driven `custom_tools` webhooks):

- **`GoalLoop`** — Persistent root agent goal (`Active | Investigating | Compacting | Paused | Completed`) with mathematically enforced bounds on turns, token budget, active child watches, and counters.
- **`Watch`** — Permanent (`Forever`) and ephemeral (`Until | ForDuration | Once`) watchers atomically linked to a parent `GoalLoop` so an agent can dynamically attach verification watches during incidents and auto-retire them when conditions recover.
- **`WatchEvent`** — Fired watch signals routed back into the root `GoalLoop` inbox.
- **`MemoryEntry`** — Shared persistent memory with automatic compaction and an S0 invariant (`no_plaintext_secrets_in_active_memory`) forbidding unredacted or secret-bearing text in `Active` memory; detected credentials are routed to `Quarantined` and increment `GoalLoop.security_alerts`.
- **`ToolAction`** — Agency-tiered adapter tools (`Read`, `Safe`, `Destructive`):
  - `Read` and `Safe` tools can run autonomously, with a temporal Cedar rate-cap on `execute_safe` (`>= 5` per caller in `10m` forbidden).
  - `Destructive` tools (and any unknown tool — fail-closed) must enter `AwaitingApproval` and can only be approved or rejected by a human `person` caller (`forbid agent on ToolAction moves [approve, reject]` + `ctx.is_person()`).

## Built-in Generic Capabilities

Any software system (web app, service fleet, database control plane, QA/build pipeline, or live-ops backend) can connect with zero custom Blood code:

- **HTTP / JSON watches (`http`, `http_json`)** — Poll any HTTP status/metrics endpoint with SSRF protection.
- **Read-only SQL watches & `sql_query` (`sql`)** — Query any ClickHouse-compatible HTTP SQL endpoint with strict read-only lexical validation (rejects DDL/DML, stacked queries, `INTO OUTFILE`, `FORMAT`/`SETTINGS` overrides, and external table functions).
- **Allowlisted local command watches & `command_tools` (`cmd`)** — Spawn exact `(program, argv)` checks directly via `std.sys.Process` (zero shell interpolation; watches restricted strictly to `read`-tier commands; `fire_on: "nonzero"` for regression watches and `fire_on: "zero"` for ephemeral `Until` recovery watches).
- **Multimodal visual oracle watches (`visual`)** — Run an optional read-tier capture/layout check command, SHA-256 fingerprint rendered PNG/JPEG/WebP screenshots (+ optional build artifact), skip unchanged renders in milliseconds via `Watch.last_cursor`, and evaluate either via an OpenAI-compatible VLM (`mode: "vlm"`, sending base64 `image_url` parts against a structured rubric) or a SHA-pinned external agent verdict file (`mode: "verdict"`). All image and verdict paths are strictly sandboxed to `visual_roots` (fail-closed if unset).
- **Tiered webhook `custom_tools`** — Declare `read`, `safe`, or `destructive` HTTP tools in JSON config with optional headers and automatic `Idempotency-Key` forwarding on writes. All tool responses and errors pass through deterministic S0 secret scrubbing before reaching the LLM or Temper memory.

## Quickstart

```sh
# 1. Verify the automaton
temper-blood admit fixtures/agent_harness.blood

# 2. Build the harness binary
blood build apps/harness --release -o ./temper-blood-harness

# 3. Start a local temper-blood node
temper-blood serve --node local --port 18090 --data /tmp/temper-harness-data

# 4. Copy the example config and point it at your endpoints / local vault file
cp apps/harness/examples/generic.example.json ./harness.local.json

# 5. Deploy the automaton, start a persistent goal, attach watches, and run
./temper-blood-harness deploy --config ./harness.local.json
./temper-blood-harness goal start --config ./harness.local.json \
  --id checkout-ops --title "Keep checkout service fast and healthy" --adapter generic --scope checkout-api
./temper-blood-harness watch add --config ./harness.local.json \
  --goal checkout-ops --id w-health --title "Checkout latency alert" \
  --kind http --spec '{"url":"http://127.0.0.1:18099/watch/latency","field":"alert"}' --lifecycle Forever
./temper-blood-harness tick --config ./harness.local.json
./temper-blood-harness status --config ./harness.local.json
```

Approve a pending destructive action as a human operator:

```sh
./temper-blood-harness approve --config ./harness.local.json \
  --action <action_id> --person operator --note "Verified rollback target"
```

## Verification

```sh
# Unit tests, static check, and lint
blood check apps/harness && blood test apps/harness && blood lint apps/harness

# Standalone 6-scenario end-to-end verification (including multimodal visual oracle watches)
node scripts/verify_harness.mjs
```
