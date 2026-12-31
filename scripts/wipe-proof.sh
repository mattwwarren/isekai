#!/usr/bin/env bash
# A full wipe on a dedicated host, end to end, on this machine (#1322).
#
# A recorded-mode oracle, a headless `--server` host and one or two real
# `--connect` clients, driven through deaths, drops, late arrivals and restarts
# by `game/tools/proof/wipe_proof_driver.gd`. Each scenario gets a host of its
# own; what it left in the oracle's `run` and `world_record` tables is checked
# as well as what the processes saw. No model is reached (D-LLM).
#
#   scripts/wipe-proof.sh                 # every scenario
#   scripts/wipe-proof.sh sole_wipe ...   # only the named ones
#
# Everything it touches is its own: a database it creates and drops, an oracle on
# a free port, and one user data directory per game process. Logs stay in a
# temporary directory, whose path is printed; they are not for publishing.
# Not part of CI.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/db-url.sh
. "${REPO_ROOT}/scripts/db-url.sh"
# shellcheck source=scripts/lib/oracle.sh
. "${REPO_ROOT}/scripts/lib/oracle.sh"
# shellcheck source=scripts/lib/godot_user_dir.sh
. "${REPO_ROOT}/scripts/lib/godot_user_dir.sh"

ALL_SCENARIOS=(
  sole_wipe party_last_death survivor recoverable_downing reconnect
  drop_in_beat arrival_in_beat stay_on_game_over racing_restarts delayed_ack
)
GODOT="${GODOT:-godot}"
WORLD="world-1"
ORACLE_TOKEN="wipe-proof-token"
# Unconditional: an inherited name could be somebody's database.
LOOP_DB_NAME="isekai_loop_wipe_$(date +%s)_$$"
DB_CREATED=0
WORK="$(mktemp -d "${TMPDIR:-/tmp}/isekai-wipe-proof.XXXXXX")"
PIDS="${WORK}/pids"
: >"${PIDS}"
COMMAND_NUMBER=0

# --- processes ---------------------------------------------------------------

stop_games() {
  local pid
  while read -r pid; do
    kill -TERM -- "-${pid}" 2>/dev/null || true
    wait "${pid}" 2>/dev/null || true
  done <"${PIDS}"
  : >"${PIDS}"
}

cleanup() {
  local status=$?
  trap - EXIT
  stop_games
  # A stopped process holds its TERM until it is continued.
  if [ -n "${ORACLE_PID}" ]; then
    kill -CONT -- "-${ORACLE_PID}" 2>/dev/null || true
  fi
  isekai_oracle_cleanup
  if [ "${DB_CREATED}" -eq 1 ]; then
    docker exec "${DB_CONTAINER_NAME}" dropdb -U "${DB_USER}" --if-exists --force "${LOOP_DB_NAME}" ||
      isekai_error "could not drop ${LOOP_DB_NAME}"
  fi
  echo "wipe-proof: logs in ${WORK}"
  exit "${status}"
}

# start_game <role> <launch switches...>
start_game() {
  local role="$1"
  shift
  mkdir -p "${DIR}/${role}-data"
  env XDG_DATA_HOME="${DIR}/${role}-data" WIPE_PROOF_DIR="${DIR}" WIPE_PROOF_ROLE="${role}" \
    setsid "${GODOT}" --headless --path "${REPO_ROOT}/game" --max-fps 60 \
    res://tools/proof/wipe_proof_main.tscn -- --skip-intro "$@" \
    >"${DIR}/${role}.log" 2>&1 &
  echo "$!" >>"${PIDS}"
}

start_host() {
  start_game host --server --port=0 "--oracle=${ORACLE_URL}" \
    "--oracle-token=${ORACLE_TOKEN}" "--world=${WORLD}"
  wait_for host floor_loaded = 1 60
  wait_for host link = 1 20
  OLD_RUN="$(state host run_id)"
  ROTATION="$(rotation)"
  wait_db "$(run_count "run_id = '${OLD_RUN}'")" 1 20
}

start_client() {
  start_game "$1" "--connect=127.0.0.1:$(state host port)"
  wait_for "$1" playing = 1 60
}

# --- what the processes say --------------------------------------------------

fail() {
  echo "wipe-proof:   ${SCENARIO}: $*" >&2
  return 1
}

state() {
  sed -n "s/^$2=//p" "${DIR}/$1.state" 2>/dev/null || true
}

# is <role> <key> <=|!=> <value>
is() {
  local now
  now="$(state "$1" "$2")"
  if [ "$3" = "=" ]; then [ "${now}" = "$4" ]; else [ -n "${now}" ] && [ "${now}" != "$4" ]; fi
}

wait_for() {
  local tries=$(($5 * 10))
  for _ in $(seq "${tries}"); do
    if is "$1" "$2" "$3" "$4"; then return 0; fi
    sleep 0.1
  done
  fail "$1 $2 is '$(state "$1" "$2")', wanted $3 $4 within $5 s"
}

# How many lines of a process's log match.
logged() {
  grep -cE -- "$2" "${DIR}/$1.log" || true
}

# wait_logged <role> <pattern> <count> <seconds>
wait_logged() {
  local tries=$(($4 * 10))
  for _ in $(seq "${tries}"); do
    if [ "$(logged "$1" "$2")" -eq "$3" ]; then return 0; fi
    sleep 0.1
  done
  fail "$1 logged '$2' $(logged "$1" "$2") times, wanted $3 within $4 s"
}

# The condition must be true at every look for the whole time.
stays() {
  local tries=$(($5 * 5))
  for _ in $(seq "${tries}"); do
    is "$1" "$2" "$3" "$4" || fail "$1 $2 became '$(state "$1" "$2")', wanted $3 $4 for $5 s"
    sleep 0.2
  done
}

send() {
  COMMAND_NUMBER=$((COMMAND_NUMBER + 1))
  echo "${COMMAND_NUMBER} $2" >"${DIR}/$1.cmd.tmp"
  mv -f "${DIR}/$1.cmd.tmp" "${DIR}/$1.cmd"
}

tell() {
  send "$1" "$2"
  wait_for "$1" last_cmd = "${COMMAND_NUMBER}" 20
}

# --- what the oracle keeps ---------------------------------------------------

query() {
  docker exec "${DB_CONTAINER_NAME}" psql -X -U "${DB_USER}" -d "${LOOP_DB_NAME}" -Atc "$1"
}

rotation() {
  query "SELECT coalesce(max(rotation), 0) FROM world_record WHERE world = '${WORLD}'"
}

run_count() {
  echo "SELECT count(*) FROM run WHERE $1"
}

wait_db() {
  local got=""
  for _ in $(seq "$3"); do
    got="$(query "$1")"
    if [ "${got}" = "$2" ]; then return 0; fi
    sleep 1
  done
  fail "database answered '${got}', wanted '$2': $1"
}

# --- shared steps ------------------------------------------------------------

peer() { state "$1" peer; }

# Down a client's body and have its owner let go: the real death, whose beat then
# runs its real 1.5 s.
die() {
  tell host "down $(peer "$1")"
  wait_for "$1" body = downed 10
  tell "$1" let_go
}

acts() {
  tell host mark
  tell "$1" walk
  wait_for host "travel_$(peer "$1")" != 0 10
}

# The old run closed once by death, the wheel turned once, one new run open.
expect_replaced() {
  local new_run
  wait_for host run_id != "${OLD_RUN}" 30
  new_run="$(state host run_id)"
  wait_for host active = 1 5
  wait_db "$(run_count "run_id = '${OLD_RUN}' AND reason = 'death' AND ended_at IS NOT NULL")" 1 10
  wait_db "SELECT count(*) FROM run_transition WHERE run_id = '${OLD_RUN}' AND new_reason = 'death'" 1 5
  wait_db "$(run_count "run_id = '${new_run}' AND ended_at IS NULL")" 1 10
  wait_db "$(run_count "started_at >= (SELECT started_at FROM run WHERE run_id = '${OLD_RUN}')")" 2 5
  [ "$(rotation)" -eq $((ROTATION + 1)) ] || fail "rotation is $(rotation), wanted $((ROTATION + 1))"
}

expect_same_run_open() {
  is host run_id = "${OLD_RUN}" || fail "the run was replaced"
  is host active = 1 || fail "the run ended"
  wait_db "$(run_count "run_id = '${OLD_RUN}' AND ended_at IS NULL")" 1 5
}

expect_on_floor_zero() {
  wait_for "$1" playing = 1 40
  wait_for "$1" floor = 0 5
  acts "$1"
}

# --- scenarios ---------------------------------------------------------------

scenario_sole_wipe() {
  start_client a
  die a
  wait_for a game_over = 1 10
  wait_for host active = 0 5
  wait_db "$(run_count "run_id = '${OLD_RUN}' AND reason = 'death'")" 1 10
  tell a restart
  expect_on_floor_zero a
  expect_replaced
}

scenario_party_last_death() {
  start_client a
  start_client b
  local first second
  first="$(peer a)" second="$(peer b)"
  tell host "down ${first}"
  tell host "down ${second}"
  wait_for a body = downed 10
  wait_for b body = downed 10
  send a let_go
  send b let_go
  wait_for a game_over = 1 10
  wait_for b game_over = 1 10
  wait_db "$(run_count "run_id = '${OLD_RUN}' AND reason = 'death' AND actors ?& array['player:${first}', 'player:${second}']")" 1 10
}

scenario_survivor() {
  start_client a
  start_client b
  die a
  wait_for host "body_$(peer a)" = dead 5
  wait_for host "body_$(peer a)" = living 10
  acts b
  expect_same_run_open
}

scenario_recoverable_downing() {
  start_client a
  tell host "down $(peer a)"
  stays host active = 1 4
  start_client b
  expect_same_run_open
}

scenario_reconnect() {
  start_client a
  start_client b
  tell b drop
  wait_for b connected = 0 5
  wait_for b playing = 1 20
  acts b
  expect_same_run_open
}

scenario_drop_in_beat() {
  start_client a
  die a
  wait_for host beat = 1 5
  tell a drop
  wait_for host active = 0 5
  expect_on_floor_zero a
  expect_replaced
}

# `b` leaves as `a` dies, and its own one-second reconnect lands in the beat.
scenario_arrival_in_beat() {
  start_client a
  start_client b
  tell host "down $(peer a)"
  wait_for a body = downed 10
  send b drop
  sleep 0.2
  send a let_go
  wait_for host arrivals_in_beat = 1 10
  wait_for a game_over = 1 10
  expect_on_floor_zero b
  is a game_over = 1 || fail "a lost its Game Over screen"
  is a body = none || fail "a still has a body"
  tell a restart
  expect_on_floor_zero a
  expect_replaced
}

scenario_stay_on_game_over() {
  local new_run
  start_client a
  start_client b
  scenario_wipe_two
  tell a restart
  expect_on_floor_zero a
  new_run="$(state host run_id)"
  # The other player's run goes on: its floor clears with `b` still waiting.
  tell host clear
  wait_for host floor_cleared = 1 10
  # Longer than a client waits before it drops a host that gives it no body.
  stays b game_over = 1 24
  is b body = none || fail "b still has a body"
  is host bodies = 1 || fail "host has $(state host bodies) bodies, wanted 1"
  tell b restart
  wait_for b playing = 1 40
  is host run_id = "${new_run}" || fail "the late join replaced the run"
  expect_replaced
}

# Both restarts reach the host while the next run is still pending, held there by a
# stopped oracle that cannot acknowledge the old one's close. The second waits for
# the first to be back: when two clients close in one network poll, Godot's own
# peer-left relay prints `Unable to send packet on channel 0, max channels: 0`, with
# or without this game's code, and the log scan would fail on it. Two joins landing
# together are `test_two_restarts_at_once_share_one_new_run`.
scenario_racing_restarts() {
  local held="run-restart: hold .*reason=run_ended run=${OLD_RUN}\$" new_run
  start_client a
  start_client b
  kill -STOP -- "-${ORACLE_PID}"
  scenario_wipe_two
  send a restart
  wait_logged host "${held}" 1 20
  send b restart
  wait_logged host "${held}" 2 20
  kill -CONT -- "-${ORACLE_PID}"
  wait_for a playing = 1 40
  wait_for b playing = 1 40
  expect_on_floor_zero a
  expect_replaced
  new_run="$(state host run_id)"
  # `waiting=2`: neither gave up and came back, so the two holds were two players.
  wait_logged host "run-restart: begin old_run=${OLD_RUN} run=${new_run} .*waiting=2 parked=0" 1 5
  wait_logged host 'run-restart: begin' 1 5
  wait_logged host "run-restart: admit .*run=${new_run}\$" 2 5
  is host bodies = 2 || fail "host has $(state host bodies) bodies, wanted 2"
}

scenario_wipe_two() {
  tell host "down $(peer a)"
  tell host "down $(peer b)"
  wait_for a body = downed 10
  wait_for b body = downed 10
  send a let_go
  send b let_go
  wait_for a game_over = 1 10
  wait_for b game_over = 1 10
}

scenario_delayed_ack() {
  start_client a
  die a
  wait_for host beat = 1 5
  kill -STOP -- "-${ORACLE_PID}"
  wait_for a game_over = 1 10
  tell a restart
  # Past both the host's 20 s log line and the client's 20 s give-up.
  sleep 26
  is host run_id = "${OLD_RUN}" || fail "a run began before the close was acknowledged"
  is host bodies = 0 || is host body_1 = none || fail "a body was admitted before the close"
  kill -CONT -- "-${ORACLE_PID}"
  expect_on_floor_zero a
  expect_replaced
}

# --- the run -----------------------------------------------------------------

run_scenario() {
  trap stop_games EXIT
  start_host
  "scenario_${SCENARIO}"
}

scan_logs() {
  local log found=0
  for log in "${DIR}"/*.log; do
    if grep -HnE 'SCRIPT ERROR|ERROR:' "${log}" >&2; then found=1; fi
    echo "wipe-proof:   ${SCENARIO}: $(basename "${log}" .log) warnings: $(grep -c 'WARNING:' "${log}" || true)"
  done
  return "${found}"
}

trap 'exit 130' INT
trap 'exit 143' TERM
trap cleanup EXIT

if [ "${SKIP_DB_UP:-0}" = "1" ]; then
  isekai_error "wipe-proof makes its own database; SKIP_DB_UP=1 is not supported"
  exit 2
fi
if [ "$#" -eq 0 ]; then set -- "${ALL_SCENARIOS[@]}"; fi
for SCENARIO in "$@"; do
  if ! [[ " ${ALL_SCENARIOS[*]} " == *" ${SCENARIO} "* ]]; then
    isekai_error "unknown scenario '${SCENARIO}' (one of: ${ALL_SCENARIOS[*]})"
    exit 2
  fi
done

"${REPO_ROOT}/scripts/db-up.sh"
if [ -n "$(docker exec "${DB_CONTAINER_NAME}" psql -X -U "${DB_USER}" -d postgres -Atc \
  "SELECT 1 FROM pg_database WHERE datname = '${LOOP_DB_NAME}'")" ]; then
  isekai_error "${LOOP_DB_NAME} already exists; refusing to touch it"
  exit 1
fi
isekai_reset_database "${LOOP_DB_NAME}"
DB_CREATED=1
DATABASE_URL="$(isekai_db_url "${LOOP_DB_NAME}")"
export DATABASE_URL

isekai_oracle_bootstrap "${WORLD}"
ORACLE_PORT="$(uv run python -c \
  'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
ORACLE_URL="http://127.0.0.1:${ORACLE_PORT}"
isekai_oracle_start recorded >"${WORK}/oracle.log" 2>&1
cd "${REPO_ROOT}"

env XDG_DATA_HOME="$(isekai_godot_data_home "${REPO_ROOT}")" "${GODOT}" --headless \
  --path "${REPO_ROOT}/game" --import >/dev/null 2>&1 || true

FAILED=0
for SCENARIO in "$@"; do
  DIR="${WORK}/${SCENARIO}"
  mkdir -p "${DIR}"
  echo "wipe-proof: ${SCENARIO}"
  # Not in a condition: that would switch `set -e` off inside the scenario.
  set +e
  (
    set -e
    run_scenario
  )
  RESULT=$?
  set -e
  # Never leave the oracle stopped for the next scenario.
  kill -CONT -- "-${ORACLE_PID}"
  LOGS=clean
  scan_logs || LOGS=errors
  if [ "${RESULT}" -eq 0 ] && [ "${LOGS}" = "clean" ]; then
    echo "wipe-proof: ${SCENARIO}: PASS"
  else
    FAILED=$((FAILED + 1))
    echo "wipe-proof: ${SCENARIO}: FAIL (scenario exit ${RESULT}, logs ${LOGS})"
  fi
done

echo "wipe-proof: $(($# - FAILED)) of $# scenarios passed"
[ "${FAILED}" -eq 0 ]
