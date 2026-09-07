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
fi

cd "${REPO_ROOT}/oracle"
uv sync --frozen
uv run alembic upgrade head
# Nothing triggers floor 0's generation on its own -- entering a floor builds the
# one below it -- so a game pointed at a fresh oracle would 404 and build nothing.
ISEKAI_WORLD_ID="${WORLD}" uv run python -m isekai_oracle.demo.seed_floor --world "${WORLD}" --floor 0

echo "loop: starting the oracle in recorded mode on ${ORACLE_URL}"
ORACLE_MODEL_MODE=recorded ORACLE_TOKEN="${ORACLE_TOKEN}" ISEKAI_WORLD_ID="${WORLD}" \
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
