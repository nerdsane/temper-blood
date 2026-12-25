#!/usr/bin/env bash
# Run the full temper-blood workspace check and test suite against an ephemeral Docker PostgreSQL 16
# container. Uses isolated per-test schemas so all live PostgreSQL tests run safely in parallel.
#
#   ./scripts/test-postgres.sh [blood test args...]
#
# Defaults to testing all workspace packages if no arguments are passed.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
PORT=${TEMPER_PG_TEST_PORT:-54329}
CONTAINER="temper-blood-pg-test-$$"

# Discover docker CLI (PATH or Homebrew Cellar)
DOCKER_BIN=${DOCKER_BIN:-}
if [ -z "$DOCKER_BIN" ]; then
  if command -v docker >/dev/null 2>&1; then
    DOCKER_BIN=$(command -v docker)
  else
    for candidate in /opt/homebrew/Cellar/docker/*/bin/docker /usr/local/bin/docker; do
      if [ -x "$candidate" ]; then
        DOCKER_BIN="$candidate"
        break
      fi
    done
  fi
fi

if [ -z "$DOCKER_BIN" ] || [ ! -x "$DOCKER_BIN" ]; then
  echo "error: docker CLI not found on PATH (set DOCKER_BIN to override)" >&2
  exit 2
fi

# Auto-detect Colima socket on macOS if DOCKER_HOST is unset and default daemon is not reachable
if [ -z "${DOCKER_HOST:-}" ] && ! "$DOCKER_BIN" info >/dev/null 2>&1; then
  if [ -S "$HOME/.colima/default/docker.sock" ]; then
    export DOCKER_HOST="unix://$HOME/.colima/default/docker.sock"
  fi
fi

cleanup() {
  "$DOCKER_BIN" rm -f "$CONTAINER" >/dev/null 2>&1 || true
}
trap cleanup EXIT
trap 'exit 130' INT TERM

echo "Starting ephemeral postgres:16-alpine container on 127.0.0.1:$PORT..."
"$DOCKER_BIN" run -d --name "$CONTAINER" \
  -e POSTGRES_USER=temper \
  -e POSTGRES_PASSWORD=temper \
  -e POSTGRES_DB=temper \
  -p "127.0.0.1:${PORT}:5432" \
  postgres:16-alpine >/dev/null

for _ in $(seq 1 120); do
  if "$DOCKER_BIN" exec "$CONTAINER" pg_isready -h 127.0.0.1 -U temper -d temper >/dev/null 2>&1; then
    break
  fi
  sleep 0.25
done

if ! "$DOCKER_BIN" exec "$CONTAINER" pg_isready -h 127.0.0.1 -U temper -d temper >/dev/null 2>&1; then
  echo "error: PostgreSQL did not become ready in time" >&2
  "$DOCKER_BIN" logs "$CONTAINER" >&2 || true
  exit 1
fi

export TEMPER_PG_URL="postgres://temper:temper@127.0.0.1:${PORT}/temper?sslmode=disable"
export BLOOD_NO_VERDICT_CACHE=1

cd "$ROOT"
echo "Running blood check..."
blood check

if [ "$#" -gt 0 ]; then
  echo "Running blood test $*..."
  blood test "$@"
else
  echo "Running full workspace blood test against PostgreSQL 16..."
  blood test pkg/ir pkg/parse pkg/policy pkg/step pkg/admit pkg/sqldb pkg/remote pkg/modules pkg/serve pkg/gateway
fi
