#!/usr/bin/env bash
# The first loop, live, with you playing it (RFC 0001 C6).
#
# Starts Postgres, the oracle in *live* mode against a real model, the game as a
# listen server you can play, and the tree viewer. Then you dodge, and a skill
# with a name the model chose appears.
#
# Usage:
#   scripts/demo.sh http://<lm-studio-host>:1234/v1
#
# The base URL is required and has no default on purpose: the LM Studio host is
# on DHCP and moves, so a hardcoded address is a wrong answer that looks like a
# working one. Confirm the address before you run this.
#
# For the recorded, no-model version -- the one CI runs -- see
# `scripts/loop-test.sh`.
set -euo pipefail

if [ "$#" -lt 1 ]; then
  echo "usage: scripts/demo.sh <lm-studio-base-url>   e.g. http://192.168.1.50:1234/v1" >&2
  exit 2
fi

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/db-url.sh
. "${REPO_ROOT}/scripts/db-url.sh"

MODEL_BASE_URL="$1"
GODOT="${GODOT:-godot}"
ORACLE_PORT="${ORACLE_PORT:-8000}"
ORACLE_URL="http://127.0.0.1:${ORACLE_PORT}"
ORACLE_TOKEN="${ORACLE_TOKEN:-demo-token}"
WORLD="${WORLD:-world-1}"
VIEWER_PORT="${VIEWER_PORT:-5174}"
HEALTH_TRIES="${HEALTH_TRIES:-60}"

ORACLE_PID=""
VIEWER_PID=""

# Process groups, not bare pids: `uv run` and `npm run` each exec a child, and
# killing only the wrapper leaves the port held.
cleanup() {
  for pid in "${ORACLE_PID}" "${VIEWER_PID}"; do
    if [ -n "${pid}" ]; then
      kill -TERM -- "-${pid}" 2>/dev/null || true
    fi
  done
}
trap cleanup EXIT INT TERM

"${REPO_ROOT}/scripts/db-up.sh"
# Derived from the container that just came up, not left to the oracle's
# `localhost:5432` default: with HOST_PORT moved off 5432 those are two
# different databases, and the second one belongs to somebody else. The demo
# keeps the container's own `app` database -- unlike the loop test, this is a
# session you come back to, and the skills you earned should still be there.
DATABASE_URL="$(isekai_db_url)"
export DATABASE_URL
echo "demo: oracle database ${DATABASE_URL}"

cd "${REPO_ROOT}/oracle"
uv sync --frozen
isekai_require_repo_revision
uv run alembic upgrade head
# Entering a floor builds the one below it, so nothing builds floor 0 unless
# somebody asks for it first.
ISEKAI_WORLD_ID="${WORLD}" uv run python -m isekai_oracle.demo.seed_floor --world "${WORLD}" --floor 0

echo "demo: oracle in live mode against ${MODEL_BASE_URL}"
ORACLE_DEMO_MODE=1 ORACLE_MODEL_MODE=live \
ORACLE_MODEL_BASE_URL="${MODEL_BASE_URL}" \
ORACLE_TOKEN="${ORACLE_TOKEN}" \
ISEKAI_WORLD_ID="${WORLD}" \
  setsid uv run uvicorn isekai_oracle.main:app --host 127.0.0.1 --port "${ORACLE_PORT}" &
ORACLE_PID=$!

for _ in $(seq "${HEALTH_TRIES}"); do
  if curl -fsS "${ORACLE_URL}/health" >/dev/null 2>&1; then
    break
  fi
  sleep 1
done
curl -fsS "${ORACLE_URL}/health" >/dev/null

cd "${REPO_ROOT}/viewer"
npm ci
# The viewer carries the same shared secret, as a query parameter: the stream's
# client is an EventSource and cannot set a header (see `src/api/skills.ts`).
VITE_API_URL="${ORACLE_URL}" VITE_ISEKAI_TOKEN="${ORACLE_TOKEN}" \
  setsid npm run dev -- --port "${VIEWER_PORT}" &
VIEWER_PID=$!

cat <<EOF

  異世界 — first loop, live
  ---------------------------------------------------------------
  Oracle   ${ORACLE_URL}   (live, ${MODEL_BASE_URL})
  Viewer   http://localhost:${VIEWER_PORT}/worlds/${WORLD}/actors/player:1
  Join     ${GODOT} --path game -- --connect=<this machine's address>

  Controls: WASD move, Shift sprint, Space jump, Ctrl dodge, C crouch,
            Alt sneak, hold Q (or middle mouse) for the social radial and aim
            with WASD, E observe, left mouse strike, right mouse block
            (a tight release is a parry), Tab warp menu.

  What to expect: roll through a square's swings and answer each one with a
  strike, a dozen times or so. The oracle notices "dodge, then strike" as a
  pattern, asks the model for a skill that comes out of it, checks the answer
  against the Effect grammar and the balance band, and grants it. It appears in
  the viewer above with the name and the flavour line the model wrote, and the
  node's panel shows the events that earned it.

  Ctrl-C in the game window stops the game; Ctrl-C here stops the oracle and
  the viewer.

EOF

cd "${REPO_ROOT}"
# No --server: a listen server is a server that also plays, which is the one
# you want in front of you.
"${GODOT}" --path game -- \
  "--oracle=${ORACLE_URL}" \
  "--oracle-token=${ORACLE_TOKEN}" \
  "--world=${WORLD}"
