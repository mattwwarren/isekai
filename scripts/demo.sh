#!/usr/bin/env bash
# The first loop, live, with you playing it (RFC 0001 C6).
#
# Starts Postgres, the oracle in *live* mode against a real model, and the tree
# viewer. It deliberately leaves the Godot host/client launch to you, so the
# service stack does not claim port 7777 or open a second game window.
#
# Usage:
#   ORACLE_MODEL_NAME=<exact-model-id> scripts/demo.sh http://<lm-studio-host>:1234/v1
#   ISEKAI_BALANCE_GATE=record scripts/demo.sh <url>   # tuning only: grant balance-refused skills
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
echo "demo: model ${ORACLE_MODEL_NAME:-qwen3.8-27b} (set ORACLE_MODEL_NAME to LM Studio's /v1/models id)"
isekai_oracle_start live "${MODEL_BASE_URL}"

cd "${REPO_ROOT}/viewer"
npm ci
# The viewer carries the same shared secret, as a query parameter: the stream's
# client is an EventSource and cannot set a header (see `src/api/skills.ts`).
VITE_API_URL="${ORACLE_URL}" VITE_ISEKAI_TOKEN="${ORACLE_TOKEN}" \
  setsid npm run dev -- --port "${VIEWER_PORT}" --strictPort &
VIEWER_PID=$!
isekai_register_process_group "${VIEWER_PID}"
# Vite otherwise silently picks 5175, 5176, ... when the requested port is
# busy, while the banner still points at VIEWER_PORT. Fail at the source and
# tell the caller which variable to change rather than advertising a stale URL.
sleep 1
if ! kill -0 "${VIEWER_PID}" 2>/dev/null; then
  echo "demo: viewer could not bind port ${VIEWER_PORT}; set VIEWER_PORT=<free-port> and retry" >&2
  exit 1
fi

cat <<EOF

  異世界 — first loop services, live
  ---------------------------------------------------------------
  Oracle   ${ORACLE_URL}   (live, ${MODEL_BASE_URL})
  Viewer   http://localhost:${VIEWER_PORT}/worlds/${WORLD}/actors/player:1

  Start host (turn-based, no debug max loadout):
    ${GODOT} --path game -- \
      --oracle=${ORACLE_URL} --oracle-token=${ORACLE_TOKEN} \
      --world=${WORLD} --turn-based

  Join from this machine:
    ${GODOT} --path game -- --connect=127.0.0.1:7777

  Join from another machine:
    ${GODOT} --path game -- --connect=<host-ip>:7777

  Controls: WASD move, Shift sprint, Space jump, Ctrl dodge, C crouch,
            Alt sneak, hold Q (or middle mouse) for the social radial and aim
            with WASD, E observe, left mouse strike, right mouse block
            (a tight release is a parry), T talk to a nearby named NPC, Tab warp
            menu. Add --touch after the game's -- separator to preview the
            mobile controls on a desktop.

  What to expect: walk up to either named NPC and press T to type a line. The
  Oracle asks the model for that character's next line and retains the short
  transcript. You can still roll through a square's swings and answer each one
  with a strike, a dozen times or so: the oracle notices "dodge, then strike"
  as a pattern, asks the model for a skill that comes out of it, checks the
  answer against the Effect grammar and the balance band, and grants it. It
  appears in the viewer above with the name and flavour line the model wrote,
  and the node's panel shows the events that earned it.

  Ctrl-C here stops the oracle and the viewer.

EOF

cd "${REPO_ROOT}"
# Keep the service stack alive while the player starts the host and any clients
# in separate terminals. The foreground helper gives the normal cleanup trap a
# process to stop when Ctrl-C is pressed here.
isekai_run_foreground tail -f /dev/null
