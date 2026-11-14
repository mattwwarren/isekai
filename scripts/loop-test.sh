#!/usr/bin/env bash
# The first loop, end to end, on this machine (RFC 0001 C6).
#
# Postgres, a recorded-mode oracle, a headless Godot server driving its own
# dodge bot, and then the one question the whole loop exists to answer: did that
# play bank a crossing? (RFC 0017 A1: a crossing banks a candidate and grants
# nothing, so `assert_grant --banked` reads the bank, not the skills route; the
# bot plays floor 0, which is not a test floor.) Recorded mode throughout, so no
# model is reached (D-LLM) and the run is CI's as much as it is yours -- `.github/workflows/ci.yml`'s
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
BASE_WORLD="${WORLD:-world-1}"
# seed_floor stores the durable-hostile setup in this separate fixture world,
# leaving BASE_WORLD's canonical floor untouched. Resolve the name from the
# same Python helper that performs the seeding; the suffix has one owner.
WORLD=""
# 60 seconds at 60fps. A square's attack cycle is about three seconds, and the
# dodge motifs want ten to twelve crossings of it.
BOT_FRAMES="${BOT_FRAMES:-3600}"
BOT_SEED="${BOT_SEED:-1}"
# The loop's own fixture, in the loop's own setup and never in a shipped floor
# (#421). Played turn by turn the bot fights at one exchange per turn, so two
# limits stop it short of `dodge_then_strike`'s threshold: a 100-point mana pool
# with no regen (D-MANA), which `--max=survival` lifts; and a hostile that dies
# in three exchanges, whose kill queues a level-up that halts the turn clock. The
# floor's hostiles are seeded durable so the bot always has something left to
# answer. Neither touches the motif's threshold, which is balance.
HOSTILE_HP_MAX="${HOSTILE_HP_MAX:-1000}"
HEALTH_TRIES="${HEALTH_TRIES:-60}"
# A database of the loop's own, not the container's `app`: that one is where a
# dev session's half-finished experiments live, and a test that shares state
# with them is a test that can be poisoned by one.
# shellcheck source=scripts/lib/oracle.sh
. "${REPO_ROOT}/scripts/lib/oracle.sh"
# shellcheck source=scripts/lib/godot_user_dir.sh
. "${REPO_ROOT}/scripts/lib/godot_user_dir.sh"
isekai_oracle_install_cleanup_trap
isekai_require_ci_skip_db_up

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

isekai_oracle_bootstrap "${BASE_WORLD}" --hostile-hp-max "${HOSTILE_HP_MAX}"
WORLD="$(cd "${REPO_ROOT}/oracle" && uv run python -m isekai_oracle.demo.seed_floor \
  --world "${BASE_WORLD}" --print-fixture-world)"

echo "loop: starting the oracle in recorded mode on ${ORACLE_URL}"
isekai_oracle_start recorded

echo "loop: driving the dodge bot for ${BOT_FRAMES} frames"
cd "${REPO_ROOT}"
# `--port=0` asks the OS for a free port: no client ever connects to this server
# (its bot is local and the oracle is reached over HTTP), and the default 7777
# collides with a listen server already running on this machine (#244).
# Godot's user:// is per worktree (#898). `env` execs godot, so the pid
# isekai_run_foreground tracks is still godot's, and uv keeps the real dir.
isekai_run_foreground env XDG_DATA_HOME="$(isekai_godot_data_home "${REPO_ROOT}")" "${GODOT}" --headless --path game --max-fps 60 -- \
  --server \
  --port=0 \
  --bot=dodge \
  --max=survival \
  "--bot-frames=${BOT_FRAMES}" \
  "--bot-seed=${BOT_SEED}" \
  "--oracle=${ORACLE_URL}" \
  "--oracle-token=${ORACLE_TOKEN}" \
  "--world=${WORLD}"

echo "loop: asking the oracle what that banked"
cd "${REPO_ROOT}/oracle"
uv run python -m isekai_oracle.demo.assert_grant \
  --base-url "${ORACLE_URL}" \
  --world "${WORLD}" \
  --actor player:1 \
  --trigger-kind dodge \
  --banked \
  --token "${ORACLE_TOKEN}"
