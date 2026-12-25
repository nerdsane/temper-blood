# temper-blood

A Blood-native implementation of Temper: a governed state-machine kernel built directly on Blood `v0.0.20`, `pkg/verify` (in-process exhaustive BFS admission), and `temperd-blood` (single-owner leases, pure-Blood `bsqlite` + TLTX durability, and durable timers).

Separate from `nerdsane/temperd-blood` (the standalone durable actor engine).

## Packages

- `pkg/ir` — Immutable Temper V2 IR, value model, bundle digest, and optimistic evolution compatibility checks.
- `pkg/parse` — Direct Quint (`.qnt`) parser and lowering to IR (no `// temper:generated` text-pasting).
- `pkg/policy` — Default-deny Cedar-style policy evaluator (`Permit` / `Forbid`) and sealed door non-disclosure boundary.
- `pkg/step` — Deterministic guard/apply evaluator, follow-ons, and hash-chained per-record event log.
- `pkg/admit` — Millisecond admission using Blood's `pkg/verify` BFS directly over `temper_step` + Policy & Proof Sheet output.
- `pkg/serve` — Runnable multi-process HTTP server wired onto `temperd-blood`.
