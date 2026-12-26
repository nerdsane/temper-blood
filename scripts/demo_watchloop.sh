#!/usr/bin/env bash
# Run fixtures/watchloop.qnt live on two nodes that share one directory of SQLite files: admit it, let its own
# timers check a real HTTP target, kill -9 one of the nodes, trip its circuit breaker, refuse an overspend, and
# change it from version 1 to version 2 while it runs. Exits 1 if anything is not as it should be.
#
#   blood build pkg/serve --release -o /tmp/temper-blood
#   bash scripts/demo_watchloop.sh [binary]
#
# Needs bash, curl and python3, and ports 18001, 18002 and 18080 free. Takes about half a minute.
set -euo pipefail

BIN=${1:-/tmp/temper-blood}
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
APP=$ROOT/fixtures/watchloop.qnt
DIR=$(mktemp -d "${TMPDIR:-/tmp}/temper-watchloop.XXXXXX")
N1=http://127.0.0.1:18001
N2=http://127.0.0.1:18002
TARGET=http://127.0.0.1:18080
P1=/automatons/watchloop/Probe/p1
SECRET=secret-demo-token
PID1= PID2= PIDT=

stop() {
  for pid in $PID1 $PID2 $PIDT; do
    kill -9 "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  done
  PID1= PID2= PIDT=
}
clean() {
  stop
  rm -rf "$DIR"
}
trap clean EXIT
trap 'exit 130' INT TERM

fail() {
  echo "FAILED: $*" >&2
  for log in "$DIR"/*.log; do echo "--- $log" >&2; tail -40 "$log" >&2; done
  exit 1
}

# ---- Requests

OWNER=(-H 'X-Caller-Role: owner' -H 'X-Caller-Person: rita')

# call <method> <url> [curl arguments]... prints the request and its answer, and leaves the status in
# CODE and the body in BODY. QUIET=1 prints nothing.
CODE= BODY=
call() {
  local method=$1 url=$2 out
  shift 2
  out=$(curl -sS -m 20 -w '\n%{http_code}' -X "$method" "$@" "$url") || out=$'\n000'
  CODE=${out##*$'\n'}
  # An answer ends in a newline.
  BODY=${out%$'\n'*} BODY=${BODY%$'\n'}
  if [ -z "${QUIET:-}" ]; then
    echo "$method $url"
    if [ ${#BODY} -gt 700 ]; then echo "  $CODE ${BODY:0:700}..."; else echo "  $CODE $BODY"; fi
  fi
}

# expect <status> [text the body must have]...
expect() {
  local want=$1 text
  shift
  [ "$CODE" = "$want" ] || fail "expected status $want, got $CODE: $BODY"
  for text in "$@"; do [[ $BODY == *"$text"* ]] || fail "expected $text in $BODY"; done
}

# get <expression over the answer `a`>
get() { python3 -c 'import json,sys; a=json.loads(sys.argv[1]); print(eval(sys.argv[2]))' "$BODY" "$1"; }

# holds <expression over the answer `a`>
holds() { [ "$(get "$1")" = True ] || fail "expected $1 in $BODY"; }

# await <seconds> <url> <expression over the answer `a`> asks as the owner until it holds.
await() {
  local until=$((SECONDS + $1)) url=$2 want=$3
  while [ $SECONDS -lt $until ]; do
    QUIET=1 call GET "$url" "${OWNER[@]}"
    if [ "$CODE" = 200 ] && [ "$(get "$want")" = True ]; then
      echo "GET $url"
      echo "  $CODE $BODY"
      return
    fi
    sleep 0.1
  done
  fail "waited $1 s for $want, and the last answer was $CODE $BODY"
}

# ---- Processes

start() { # name port
  "$BIN" serve --node "$1" --port "$2" --sql-dir "$DIR/sql" \
    --door-override "target_health=$TARGET" --vault-key "probe_token=$SECRET" 2>>"$DIR/$1.log" &
}

ready() { # url pid what
  for _ in $(seq 100); do
    # A process that could not take its port has exited, and something else may be answering there.
    kill -0 "$2" 2>/dev/null || fail "$3 did not start"
    if curl -sf -m 1 -o /dev/null "$1" 2>/dev/null; then return; fi
    sleep 0.05
  done
  fail "$3 did not answer"
}

# The columns of the probes' table, read from its file by Python's own SQLite.
columns() { python3 -c 'import sqlite3,sys; print(" ".join(r[1] for r in sqlite3.connect("file:%s?mode=ro" % sys.argv[1], uri=True).execute("PRAGMA table_info(\"Probe\")")))' "$DIR/sql/watchloop.db"; }

checks() { grep -c '^check' "$DIR/target.log" || true; }

# ---- The target the automaton watches, and the versions of the automaton

# It answers 500 while the file `down` is there, and after six seconds while `slow` is. It logs whether
# the key came, and never the key.
cat >"$DIR/target.py" <<'PY'
import http.server, os, sys, time
here, secret = sys.argv[1], sys.argv[2]
class Target(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/ready":
            return self.answer(200, b"{}")
        down = os.path.exists(here + "/down")
        key = "right" if self.headers.get("X-Key-probe-token") == secret else "missing"
        print("check", self.path, "key:" + key, "idempotency:" + str(self.headers.get("Idempotency-Key")), "answered:" + ("500" if down else "200"), flush=True)
        if os.path.exists(here + "/slow"):
            time.sleep(6)
        self.answer(500, b'{"error":"down"}') if down else self.answer(200, b'{"score":98,"cost":2}')
    def answer(self, status, body):
        try:
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        except OSError:
            pass
    def log_message(self, *a):
        pass
http.server.ThreadingHTTPServer(("127.0.0.1", 18080), Target).serve_forever()
PY

cat >"$DIR/versions.py" <<'PY'
import sys
source, out = open(sys.argv[1]).read(), sys.argv[2]
def change(text, old, new, times=1):
    assert text.count(old) == times, (old, text.count(old))
    return text.replace(old, new)
# Without its budget guard, `remediate` can spend past the ceiling.
open(out + "/broken.qnt", "w").write(change(source,
    '    require(t.spent + i.cost <= t.budget, "Remediation cannot exceed the hard budget ceiling."),\n', ""))
# Version 2 adds a field, with the value stored records get, and a move that sets it.
v2 = change(source, "    last_score: int,\n  }", "    last_score: int,\n    note: str,\n  }")
v2 = change(v2, "      last_score: 100,\n", '      last_score: 100,\n      note: "",\n')
v2 = change(v2, "  type ActIn = ", "  type NoteIn = { note: str }\n  type ActIn = ")
v2 = change(v2, '    { name: "halt", from:', '    { name: "annotate", from: Statuses([Idle, Checking, Escalated, Halted]) },\n    { name: "halt", from:')
v2 = change(v2, '"resume", "resolve"] })', '"resume", "resolve", "annotate"] })', 2)
v2 = change(v2, "  val within_budget: bool", '''  pure val initial: Row = {
    phase: Idle, title: "", budget: 0, spent: 0, retries: 0, max_retries: 1, halted: false, last_score: 100, note: "new in version 2",
  }

  pure def annotate_guard(t: Row, i: NoteIn, c: Ctx): bool = require(i.note != "", "A note says something.")
  pure def annotate_apply(t: Row, i: NoteIn, c: Ctx): Move[Row, Do, Msg, Ask] = {
    next: { ...t, note: i.note },
    follow: [],
  }

  val within_budget: bool''')
open(out + "/v2.qnt", "w").write(v2)
import json
json.dump({"base_version": 1, "source": v2}, open(out + "/evolve.json", "w"))
PY
python3 "$DIR/versions.py" "$APP" "$DIR"

echo "== 1. A target to watch, and two nodes over one directory"
python3 "$DIR/target.py" "$DIR" "$SECRET" >"$DIR/target.log" 2>&1 & PIDT=$!
start n1 18001; PID1=$!
start n2 18002; PID2=$!
ready $TARGET/ready $PIDT "the target"
ready $N1/health $PID1 n1
ready $N2/health $PID2 n2
call GET $N1/health; expect 200 '"node":"n1"' '"automatons":[]' '"apps":[]'
call GET $N2/health; expect 200 '"node":"n2"' '"automatons":[]' '"apps":[]'

echo; echo "== 2. n1 admits watchloop.qnt, and n2 has it at once"
call POST $N1/automatons --data-binary "@$APP"; expect 200 '"app":"watchloop"' '"version":1'
echo "  admitted in $(get 'a["admit_ms"]') ms, bundle $(get 'a["bundle_hash"]'), $(get 'a["proofs"][0]["states"]') states, $(get 'a["proofs"][0]["transitions"]') transitions"
holds 'a["proofs"][0]["exhaustive"] and len(a["proofs"][0]["rules"]) == 3'
QUIET=1 call GET $N2/automatons/watchloop/sheet; expect 200 'Policy of watchloop, version 1' 'within_budget' 'probe_token'
echo "GET $N2/automatons/watchloop/sheet"
sed 's/^/  | /' <<<"$BODY"

call GET $N2/status; expect 200 '"ok":true' '"backend":"sqlite"' '"name":"watchloop","version":1'
echo "  the table Probe has the columns: $(columns)"

echo; echo "== 3. Without its budget guard it is refused, with the run that overspends"
call POST $N1/automatons --data-binary "@$DIR/broken.qnt"; expect 422 'within_budget' '"move":"remediate"'
holds '[s["move"] for s in a["counterexample"]["trace"]][-1] == "remediate"'

echo; echo "== 4. Nobody in particular may not create a probe"
CREATE='{"title":"api-monitor","budget":100,"max_retries":2,"req_id":"c1"}'
call POST $N1$P1/create -d "$CREATE"; expect 403 'NoMatchingPermit'

echo; echo "== 5. The owner may. Then the automaton's own 5 s timer calls the target"
call POST $N1$P1/create "${OWNER[@]}" -d "$CREATE"
expect 200 '"status":"Idle"' '"pending_timers":1' '"node":"n1"' '"duplicate":false'
call POST $N1$P1/create "${OWNER[@]}" -d "$CREATE"; expect 200 '"duplicate":true' '"event_seq":1'
echo "   Any node answers for any record"
call GET $N2$P1 "${OWNER[@]}"; expect 200 '"node":"n2"' '"status":"Idle"' '"event_seq":1'
await 12 $N1$P1 'a["row"]["spent"] == 2'
holds 'a["status"] == "Idle" and a["row"]["last_score"] == 98 and a["pending_timers"] == 1 and a["event_seq"] == 3'
cat "$DIR/target.log"
grep -q '^check /health key:right idempotency:[0-9a-f]* answered:200' "$DIR/target.log" || fail "the target did not get the key"

echo; echo "== 6. kill -9 n1 (process $PID1). From here n2 has all the work"
kill -9 "$PID1"; wait "$PID1" 2>/dev/null || true; PID1=
KILLED=$SECONDS BEFORE=$(checks)
until [ "$(checks)" -gt "$BEFORE" ]; do
  [ $((SECONDS - KILLED)) -lt 30 ] || fail "n2 never called the target"
  sleep 0.1
done
echo "  n2 called the target about $((SECONDS - KILLED)) s after the kill"
await 5 $N2$P1 'a["row"]["spent"] >= 4 and a["status"] == "Idle"'
holds 'a["node"] == "n2" and a["pending_timers"] == 1'
call GET $N2$P1/events "${OWNER[@]}"; expect 200 '"chain_valid":true'
holds '[e["move"] for e in a["events"]][:5] == ["create", "tick_check", "check_ok", "tick_check", "check_ok"]'
get '"\n".join("  %2d %-12s %-10s -> %-10s by %-14s %s" % (e["seq"], e["move"], e["from_status"], e["to_status"], e["cause"], e["event_hash"][:16]) for e in a["events"])'

echo; echo "== 7. The target goes down. Two failed checks trip the breaker"
touch "$DIR/down"
await 25 $N2$P1 'a["status"] == "Halted"'
holds 'a["row"]["halted"] and a["row"]["retries"] == 2 and a["pending_timers"] == 0'
rm "$DIR/down"; touch "$DIR/slow"
echo "   The owner resumes it, and raises an alert during a slow check"
call POST $N2$P1/resume "${OWNER[@]}" -d '{"req_id":"r1"}'; expect 200 '"status":"Idle"' '"pending_timers":1'
await 12 $N2$P1 'a["status"] == "Checking"'
call POST $N2$P1/check_alert "${OWNER[@]}" -d '{"score":10,"cost":1,"req_id":"a1"}'; expect 200 '"status":"Escalated"'
echo "   500 is past the budget of 100"
call POST $N2$P1/remediate "${OWNER[@]}" -d '{"cost":500,"req_id":"m1"}'
expect 422 '"code":"guard"' '"reason":"Remediation cannot exceed the hard budget ceiling."'
call POST $N2$P1/remediate "${OWNER[@]}" -d '{"cost":5,"req_id":"m1"}'; expect 200 '"status":"Idle"'
rm "$DIR/slow"

echo; echo "== 8. n1 comes back and deploys version 2, and the probe goes on under it on both"
start n1 18001; PID1=$!
ready $N1/health $PID1 n1
call POST $N1/automatons/watchloop/evolve --data-binary "@$DIR/evolve.json"; expect 403 'NoMatchingPermit'
call POST $N1/automatons/watchloop/evolve "${OWNER[@]}" --data-binary "@$DIR/evolve.json"; expect 200 '"version":2'
echo "  admitted in $(get 'a["admit_ms"]') ms, bundle $(get 'a["bundle_hash"]')"
call GET $N2$P1 "${OWNER[@]}"; expect 200 '"app_version":2' '"note":"new in version 2"' '"node":"n2"'
[[ " $(columns) " == *" note "* ]] || fail "the table has no column for the new field: $(columns)"
echo "  the table Probe has the columns: $(columns)"
SPENT=$(get 'a["row"]["spent"]')
call POST $N2$P1/annotate "${OWNER[@]}" -d '{"note":"live under version 2","req_id":"n1"}'
expect 200 '"app_version":2' '"note":"live under version 2"'
await 20 $N2$P1 "a['row']['spent'] > $SPENT and a['status'] == 'Idle' and a['row']['note'] == 'live under version 2'"
call GET $N2$P1/events "${OWNER[@]}"; expect 200 '"chain_valid":true'
echo "  $(get 'len(a["events"])') events, still one chain"
call POST $N1/automatons/watchloop/evolve "${OWNER[@]}" --data-binary "@$DIR/evolve.json"; expect 409 'stale_version'

echo; echo "== 9. Nothing left behind"
if grep -rqF "$SECRET" "$DIR/sql" "$DIR"/*.log; then fail "the key was written somewhere"; fi
echo "  the key is in no log, no record and no file of the database"
echo "  the nodes' logs:"
sed 's/^/  | /' "$DIR/n1.log" "$DIR/n2.log"
stop
if pgrep -f "$DIR" >/dev/null; then fail "a process is still running: $(pgrep -fl "$DIR")"; fi
echo "  no process is left"
echo; echo "PASSED: watchloop.qnt ran live, survived kill -9 failover, enforced policy/budget/circuit-breaker, and evolved v1 -> v2"
