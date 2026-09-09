#!/usr/bin/env bash
# The first loop, end to end, on this machine (RFC 0001 C6).
#
# Postgres, a recorded-mode oracle, a headless Godot server driving its own
# dodge bot, and then the one question the whole loop exists to answer: did that
# play earn a skill? Recorded mode throughout, so no model is reached (D-LLM)
# and the run is CI's as much as it is yours -- `.github/workflows/ci.yml`'s
# `loop` job runs this same sequence.
#
# For the live version, against a real model, see `scripts/demo.sh`.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/db-url.sh
. "${REPO_ROOT}/scripts/db-url.sh"

GODOT="${GODOT:-godot}"
ORACLE_PORT="${ORACLE_PORT:-8000}"
ORACLE_URL="http://127.0.0.1:${ORACLE_PORT}"
# Fixed rather than empty: an empty token disables the check, so a loop run with
# one would prove the plumbing works only in the case where nothing is checked.
ORACLE_TOKEN="${ORACLE_TOKEN:-loop-test-token}"
WORLD="${WORLD:-world-1}"
# 60 seconds at 60fps. A square's attack cycle is about three seconds, and the
# dodge motifs want ten to twelve crossings of it.
BOT_FRAMES="${BOT_FRAMES:-3600}"
BOT_SEED="${BOT_SEED:-1}"
HEALTH_TRIES="${HEALTH_TRIES:-60}"
# A database of the loop's own, not the container's `app`: that one is where a
# dev session's half-finished experiments live, and a test that shares state
# with them is a test that can be poisoned by one.
LOOP_DB_NAME="${LOOP_DB_NAME:-isekai_loop}"

ORACLE_PID=""

# The whole process group, not just the pid: `uv run` execs a child, and killing
# only the wrapper leaves uvicorn holding the port so the next run cannot bind.
cleanup() {
  if [ -n "${ORACLE_PID}" ]; then
    kill -TERM -- "-${ORACLE_PID}" 2>/dev/null || true
    wait "${ORACLE_PID}" 2>/dev/null || true
  fi
}
# On failure too, or a red run leaks the oracle it started and the next one
# cannot bind the port.
trap cleanup EXIT INT TERM

if [ "${SKIP_DB_UP:-0}" != "1" ]; then
  "${REPO_ROOT}/scripts/db-up.sh"
  # `app` is the only database the image creates for itself, so the loop's own
  # has to be asked for. `psql` runs inside the container, so the host needs no
  # client of its own.
  if [ -z "$(docker exec "${DB_CONTAINER_NAME}" psql -U "${DB_USER}" -d postgres \
    -tAc "SELECT 1 FROM pg_database WHERE datname = '${LOOP_DB_NAME}'")" ]; then
    echo "loop: creating database ${LOOP_DB_NAME}"
    docker exec "${DB_CONTAINER_NAME}" createdb -U "${DB_USER}" "${LOOP_DB_NAME}"
  fi
  DATABASE_URL="$(isekai_db_url "${LOOP_DB_NAME}")"
elif [ -z "${DATABASE_URL:-}" ]; then
  # SKIP_DB_UP means somebody else's Postgres -- CI's service container -- and
  # only they know where it is. Guessing lands on the oracle's `localhost:5432`
  # default, which is exactly the address this script must never assume.
  echo "loop: SKIP_DB_UP=1 requires DATABASE_URL to be set (see the loop job in .github/workflows/ci.yml)" >&2
  exit 2
fi
# Exported before any oracle command, and never left to the oracle's own
# default: `alembic` and `uvicorn` below both read it, and a default that
# happens to point at another project's database is the bug this guards.
export DATABASE_URL
echo "loop: oracle database ${DATABASE_URL}"

cd "${REPO_ROOT}/oracle"
uv sync --frozen
isekai_require_repo_revision
uv run alembic upgrade head
# Nothing triggers floor 0's generation on its own -- entering a floor builds the
# one below it -- so a game pointed at a fresh oracle would 404 and build nothing.
ISEKAI_WORLD_ID="${WORLD}" uv run python -m isekai_oracle.demo.seed_floor --world "${WORLD}" --floor 0

echo "loop: starting the oracle in recorded mode on ${ORACLE_URL}"
ORACLE_DEMO_MODE=1 ORACLE_MODEL_MODE=recorded ORACLE_TOKEN="${ORACLE_TOKEN}" ISEKAI_WORLD_ID="${WORLD}" \
  setsid uv run uvicorn isekai_oracle.main:app --host 127.0.0.1 --port "${ORACLE_PORT}" &
ORACLE_PID=$!

for _ in $(seq "${HEALTH_TRIES}"); do
  if curl -fsS "${ORACLE_URL}/health" >/dev/null 2>&1; then
    break
  fi
  sleep 1
done
curl -fsS "${ORACLE_URL}/health" >/dev/null

echo "loop: driving the dodge bot for ${BOT_FRAMES} frames"
cd "${REPO_ROOT}"
# `--max-fps` rather than `--fixed-fps`: every cooldown, telegraph and motif
# window in this codebase is measured in real milliseconds, so a run that
# simulates faster than the clock would compress an hour of play into a second
# and refuse every verb it pressed.
"${GODOT}" --headless --path game --max-fps 60 -- \
  --server \
  --realtime \
  --bot=dodge \
  "--bot-frames=${BOT_FRAMES}" \
  "--bot-seed=${BOT_SEED}" \
  "--oracle=${ORACLE_URL}" \
  "--oracle-token=${ORACLE_TOKEN}" \
  "--world=${WORLD}"

echo "loop: asking the oracle what that earned"
cd "${REPO_ROOT}/oracle"
uv run python -m isekai_oracle.demo.assert_grant \
  --base-url "${ORACLE_URL}" \
  --world "${WORLD}" \
  --actor player:1 \
  --trigger-kind dodge \
  --token "${ORACLE_TOKEN}"
