#!/usr/bin/env bash
# Writes the Lean again from the Blood source and checks every proof with Lean's kernel. It then plants defects in a
# copy of the source, and fails unless Lean refuses each one.
#
#   ./check.sh           everything, in about a minute
#   ./check.sh --write   write proofs/Policy.lean and proofs/Sepcheck.lean from the source as it is, and stop
#
#   BLOOD   the compiler, 0.0.20
#   LEAN    lean 4.34.0, or elan's `lean`, which takes the version from proofs/lean-toolchain
#   TURNS   how many made-up questions of each kind to put to Blood and to the Lean, 1000 if it is not given
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
BLOOD="${BLOOD:-/tmp/blood-eval/blood-0.0.20/blood}"
LEAN="${LEAN:-$HOME/.elan/bin/lean}"
TURNS="${TURNS:-1000}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
TIMEFORMAT='    %R s'

atc=apps/sydney-atc/sepcheck
sepcheck=($atc/types.blood $atc/flight.blood $atc/check.blood)
policy=(pkg/ir/ir.blood pkg/ir/value.blood pkg/ir/expr.blood pkg/policy/eval.blood pkg/policy/temporal.blood)
policy_roots=()
for f in decide_move decide_move_with_history decide_read_field decide_app_change decide_app_change_with_history \
    decide_app_read allowed_read_fields may_lift Decision.or; do policy_roots+=(--root "temper_policy.$f"); done
# The parts of an app that a decision never looks into.
opaque=()
for t in Value MoveIr FieldType ExprPool Row PredicateIr RuleIr MarkIr TimerDecl StatusTimer ImportDecl ModuleDecl \
    DoorDecl; do opaque+=(--opaque "temper_ir.$t"); done

echo "== blood-to-lean"
(cd "$here" && BLOOD_DB="$work/tool-store" "$BLOOD" build . --release -o "$work/blood-to-lean")

# Writes both models from the source under $1 to the folder $2.
extract() {
  (cd "$1" && "$work/blood-to-lean" --root sepcheck.check --out "$2/Sepcheck.lean" "${sepcheck[@]}" &&
    "$work/blood-to-lean" "${policy_roots[@]}" "${opaque[@]}" --out "$2/Policy.lean" "${policy[@]}")
}

if [ "${1:-}" = --write ]; then extract "$repo" "$here/proofs"; exit; fi

# Checks the files $2.. in the folder $1, and stops at the first that Lean refuses.
prove() {
  (cd "$1" && shift && for f in "$@"; do echo "  lean $f.lean" && time LEAN_PATH=. "$LEAN" -o "$f.olean" "$f.lean" || exit 1; done)
}

echo "== The Lean that is kept is what the source says"
mkdir "$work/lean"
extract "$repo" "$work/lean"
diff "$here/proofs/Policy.lean" "$work/lean/Policy.lean"
diff "$here/proofs/Sepcheck.lean" "$work/lean/Sepcheck.lean"

echo "== Every proof"
cp "$here"/proofs/{Blood,PolicyProofs,SepcheckProofs,Audit}.lean "$here/proofs/lean-toolchain" "$work/lean/"
(cd "$work/lean" && "$LEAN" --version)
prove "$work/lean" Blood Policy Sepcheck PolicyProofs SepcheckProofs Audit

echo "== $TURNS made-up questions of each kind, put to Blood and to the Lean"
mkdir "$work/src"
(cd "$repo" && tar cf - vendor/verify pkg/ir pkg/policy "$atc" tools/blood-to-lean/compare) | tar xf - -C "$work/src"
echo "Workspace { members: [\"vendor/verify\", \"pkg/ir\", \"pkg/policy\", \"$atc\", \"tools/blood-to-lean/compare\"] }" > "$work/src/workspace.blood"
compare=tools/blood-to-lean/compare
(cd "$work/src/$compare" && BLOOD_DB="$work/compare-store" "$BLOOD" build . --release -o "$work/compare")
(cd "$work/src" && "$work/blood-to-lean" --root compare.flight --root compare.policy "${opaque[@]}" --out "$work/lean/Model.lean" \
  "${sepcheck[@]}" "${policy[@]}" $compare/roll.blood $compare/flights.blood $compare/policies.blood)
prove "$work/lean" Model
for kind in flights policies; do
  # A trap ends the program, so each turn is a run of its own. Blood exits 134 for one.
  for turn in $(seq 1 "$TURNS"); do
    code=0; "$work/compare" $kind "$turn" 2>"$work/err" || code=$?
    if [ $code != 0 ]; then grep -q '^blood trap' "$work/err" && echo trap; fi
  done > "$work/$kind.blood"
  (cd "$work/lean" && LEAN_PATH=. "$LEAN" --run "$here/compare/Turns.lean" $kind 1 "$TURNS") > "$work/$kind.lean"
  [ "$(wc -l < "$work/$kind.blood")" -eq "$TURNS" ]
  diff "$work/$kind.blood" "$work/$kind.lean"
  echo "  $kind: the same $TURNS answers, $(grep -c '^trap' "$work/$kind.lean" || true) of them a trap"
done

echo "== Planted defects, which Lean has to refuse"
# defect <what it does> <file> <old> <new> <the proofs that should fail>
defect() {
  local dir="$work/defect"
  rm -rf "$dir"; mkdir -p "$dir/lean"
  (cd "$repo" && tar cf - pkg/ir pkg/policy "$atc") | tar xf - -C "$dir"
  OLD="$3" NEW="$4" perl -0pi -e '$n = s/\Q$ENV{OLD}\E/$ENV{NEW}/g; END { exit($n == 1 ? 0 : 1) }' "$dir/$2" || { echo "the source no longer says: $3"; exit 1; }
  extract "$dir" "$dir/lean"
  cp "$work"/lean/{Blood.olean,PolicyProofs.lean,SepcheckProofs.lean,lean-toolchain} "$dir/lean/"
  prove "$dir/lean" Policy Sepcheck > /dev/null 2>&1 || { echo "the model of this defect is not Lean: $1"; exit 1; }
  local code=0
  (cd "$dir/lean" && LEAN_PATH=. "$LEAN" "$5.lean") > "$dir/out" 2>&1 || code=$?
  [ $code != 0 ] || { echo "Lean proved it all the same: $1"; exit 1; }
  # A proof may also fail over a change that does no harm. So one of the worked examples has to come out wrong too.
  local n wrong=
  for n in $(sed -n 's/^[A-Za-z]*\.lean:\([0-9]*\):[0-9]*: error.*/\1/p' "$dir/out"); do
    [ -n "$wrong" ] || wrong="$(sed -n "${n}s/^example.* : \(.*\) := by .*/\1/p" "$dir/lean/$5.lean")"
  done
  [ -n "$wrong" ] || { echo "no example comes out wrong: $1"; cat "$dir/out"; exit 1; }
  echo "  refused, lean exits $code with $(grep -c ': error' "$dir/out") errors: $1"
  echo "    no longer so: $wrong"
}
eval=pkg/policy/eval.blood
defect "a permit wins over a forbid that comes after it" $eval '{ permitted = true }' '{ return .Allow }' PolicyProofs
defect "with no statement that applies, the answer is yes" $eval 'if permitted { .Allow } else { no_permit() }' '.Allow' PolicyProofs
defect "a permit counts before its prerequisite is met" $eval 'if !counts { continue }' 'if !counts && s.decide is .Forbid { continue }' PolicyProofs
defect "an agent uses roles it was not hired for" $eval '.HasRole(role) => hired.contains(role)' '.HasRole(_) => true' PolicyProofs
defect "4 nm counts as enough" $atc/flight.blood '324_000_000_000_000' '207_360_000_000_000' SepcheckProofs
defect "the other aircraft is looked at in the wrong second" $atc/flight.blood 'b.alt60_at(tb)' 'b.alt60_at(ta)' SepcheckProofs
defect "the last of the 21 steps is left out" $atc/check.blood 'STEPS: i64 = 21' 'STEPS: i64 = 20' SepcheckProofs
defect "a path under 3,000 ft is no violation" $atc/check.blood '{ s.is_low = true; s.count(k) }' '{ s.is_low = true }' SepcheckProofs

echo "== Blood it can't translate, which it has to refuse"
# refuse <the body of a function>
refuse() {
  printf 'namespace t\n\npub fn f(a: i64) -> i64 {\n    %s\n}\n' "$1" > "$work/t.blood"
  rm -f "$work/T.lean"
  if "$work/blood-to-lean" --root t.f --out "$work/T.lean" "$work/t.blood" 2>"$work/err" || [ -e "$work/T.lean" ]; then echo "it took: $1"; exit 1; fi
  echo "  $(sed "s|$work/||" "$work/err")"
}
refuse 'let i = a; while i > 0 { i -= 1 }; i'
refuse 'let x: u8 = 3; a'
refuse 'std.time.now().to_i64()'
refuse 'a & 7'
refuse 'g(a)'
echo "All of it holds."
