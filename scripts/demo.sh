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

# shellcheck source=scripts/lib/oracle.sh
. "${REPO_ROOT}/scripts/lib/oracle.sh"
isekai_oracle_install_cleanup_trap

"${REPO_ROOT}/scripts/db-up.sh"
# Derived from the container that just came up, not left to the oracle's
# `localhost:5432` default: with HOST_PORT moved off 5432 those are two
# different databases, and the second one belongs to somebody else. The demo
# keeps the container's own `app` database -- unlike the loop test, this is a
# session you come back to, and the skills you earned should still be there.
DATABASE_URL="$(isekai_db_url)"
export DATABASE_URL
echo "demo: oracle database ${DATABASE_URL}"

isekai_oracle_bootstrap "${WORLD}"

echo "demo: oracle in live mode against ${MODEL_BASE_URL}"
isekai_oracle_start live "${MODEL_BASE_URL}"

cd "${REPO_ROOT}/viewer"
npm ci
# The viewer carries the same shared secret, as a query parameter: the stream's
# client is an EventSource and cannot set a header (see `src/api/skills.ts`).
VITE_API_URL="${ORACLE_URL}" VITE_ISEKAI_TOKEN="${ORACLE_TOKEN}" \
  setsid npm run dev -- --port "${VIEWER_PORT}" &
VIEWER_PID=$!
isekai_register_process_group "${VIEWER_PID}"

cat <<EOF

  異世界 — first loop, live
  ---------------------------------------------------------------
  Oracle   ${ORACLE_URL}   (live, ${MODEL_BASE_URL})
  Viewer   http://localhost:${VIEWER_PORT}/worlds/${WORLD}/actors/player:1
  Join     ${GODOT} --path game -- --connect=<this machine's address>

  Controls: WASD move, Shift sprint, Space jump, Ctrl dodge, C crouch,
            Alt sneak, hold Q (or middle mouse) for the social radial and aim
            with WASD, E observe, left mouse strike, right mouse block
            (a tight release is a parry), Tab warp menu. Add --touch after the
            game's -- separator to preview the mobile controls on a desktop.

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
# you want in front of you. The live first-loop demo uses the continuous combat
# clock; the turn-based mechanics playground remains the default for direct
# launches and can still be selected there with --turn-based.
isekai_run_foreground "${GODOT}" --path game -- \
  "--oracle=${ORACLE_URL}" \
  "--oracle-token=${ORACLE_TOKEN}" \
  "--world=${WORLD}" \
  --realtime
