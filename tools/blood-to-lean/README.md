# blood-to-lean

Writes pure Blood functions as Lean 4, so that Lean's kernel can check proofs about them. It works on the source as it is: it reads the files, takes the functions you name with all that they reach, and writes each as a Lean function of the same name.

```bash
./check.sh           # writes the Lean again, checks every proof, and plants eight defects that Lean must refuse
./check.sh --write   # after a change to the Blood source: write proofs/Policy.lean and proofs/Sepcheck.lean again
```

It needs Blood 0.0.20 (`BLOOD`) and `elan` (`LEAN`), which takes Lean 4.34.0 from `proofs/lean-toolchain`. There is no Mathlib.

## What is proved

**The policy of the kernel**, `pkg/policy/eval.blood` and `temporal.blood`, in [proofs/PolicyProofs.lean](proofs/PolicyProofs.lean). Each holds for every app, caller and past:

| Theorem | What it says of a move |
| --- | --- |
| `default_deny` | If no `Permit` applies, the answer is no. |
| `forbid_overrides_permit` | If a `Forbid` applies, the answer is `ExplicitForbid`, whatever else applies and in whatever order. |
| `unmet_prerequisite_denies` | If each `Permit` for the move waits on a clause about the past that does not hold, the answer is never `Allow`. |
| `nothing_before_its_prerequisite` | If each asks that another move was made once, and it never was, the answer is never `Allow`. |
| `past_not_looked_up_denies` | The same where nobody looked up the past. |
| `allow_has_a_grant` | An `Allow` comes from a `Permit` that names this move, and names this caller. |
| `hired_agent_keeps_to_its_roles` | An agent hired for some roles is let through only by one of those, which its person has too, or by its kind. |
| `hiring_adds_nothing`, `forbids_open_nothing` | Neither hiring for less nor one more `Forbid` ever opens a move. |
| `hired_agent_changes_no_app`, `agent_lifts_no_rule_on_itself` | An agent hired for some roles never changes the app, and none lifts a rule about itself. |
| `read_has_a_grant`, `or_adds_nothing` | A read needs a `Permit` as well, and joining two decisions gives nothing that neither gave. |

**The separation check of the Sydney ATC app**, `apps/sydney-atc/sepcheck`, which runs as WebAssembly, in [proofs/SepcheckProofs.lean](proofs/SepcheckProofs.lean):

| Theorem | What it says |
| --- | --- |
| `approved_is_separated` | Take any input. If `check` approves, then at each of the 21 moments the path it writes down is at 3,000 ft or higher, and 5 nm or 1,000 ft from all traffic and all active clearances. |
| `gap_symmetric` | The gap from A to B is the gap from B to A. |
| `zero_distance_alerts` | Two aircraft at one point are never safe. |
| `more_room_stays_safe` | More distance and more height never make a safe gap unsafe. |

`proofs/Audit.lean` prints what each theorem rests on. It fails if that is anything but Lean's own `propext`, `Quot.sound` and `Classical.choice`, so a `sorry` or an axiom of ours does not get past it.

## What you have to trust

Lean checks the proofs. It does not check that the Lean says what the Blood does. That rests on this tool, on [proofs/Blood.lean](proofs/Blood.lean), which says what Blood's own operations mean, and on the Blood compiler. `check.sh` tests the first two: it puts 1,000 made-up questions of each kind to the compiled Blood and to the Lean, and every answer has to be the same, traps included. That is a test and no proof.

- Integers are checked against 64 bits at each step, as Blood does. A theorem says what follows from an answer. Where the program would trap there is no answer.
- `approved_is_separated` is about 21 moments, 15 s apart. It says nothing of the time between two of them, nor of whether the traffic flies as the picture says.
- The JSON in front of `check` and the WebAssembly boundary are not in the proofs.
- For the policy, whoever calls it has to look up the right predicates and the right past. The proofs take both as given.

## The Blood it can translate

- structs and enums, with defaults, and enums that hold themselves; `Option`, `Vec`, pairs, `str`, `bool`, `i64`, `u64`
- constants that are written out
- functions, companions and methods, with named and default arguments, and closures passed to them
- one `mut` parameter, in a function that gives nothing else back
- one way to fail, with `fail`, `?` and `catch`
- `let`, `let .. else`, assignment to a local or to its fields, `push`, `return`
- `if`, `match` and `is`, with `|` and number patterns; `for` over ranges and lists, with `break` and `continue`
- arithmetic, comparison, `&&`, `||`, `??`, list comprehensions, `"$x"` in texts, and the few methods of `std` in `std_method` in `body.blood`

It refuses anything else that is reached, with the file and line, and writes nothing. That is so for `while`, generics, services and `needs`, slices, floats and other widths of integer, maps and sets, tuples of three or more, guards on match arms, functions that call each other in a circle, and bits. `pkg/serve/auth.blood` is out of reach for now: its checks are made of slices, bytes and calls to `std`'s cryptography.

`--opaque` leaves the insides of a type out. The Lean then has a type of which nothing is known, and a function that looks into it is refused.
