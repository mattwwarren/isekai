#!/usr/bin/env bash
# Play a bounded deterministic run through the real Godot scene tree.
#
# This is the mechanics integration gate: the bot uses the generated room graph,
# collision-aware movement, real combat verbs, event/level-up choices, stairs,
# and floor loading. It does not exercise free-form conversation; that surface
# has its own recorded-oracle API tests. The run is turn-based, the only mode
# the game has (D-TURN).
#
# Determinism is part of the gate (D-WALL): with REPLAY=1 every seed is played
# twice under --fixed-fps and must produce the same signature both times, then
# once more at FIXED_FPS_ALT, which must match too: a run is a function of its
# seed, not of the frame rate. The first seed is also played twice with
# --fixed-fps omitted, so physics steps on real elapsed time. Those two runs
# must match each other and the fixed-fps signature: a run is not a function of
# the wall clock either.
#
# GAMEPLAY_REPEAT=N plays that unfixed leg N times instead of twice (default 2).
# A race that shows in a few runs in ten slips past a pair, so soak it:
# `SEEDS=43 GAMEPLAY_REPEAT=20 scripts/gameplay-test.sh` plays seed 43 twice
# fixed and once at FIXED_FPS_ALT, then twenty times unfixed, and fails unless
# all twenty match each other and the fixed signature. Every run is played and
# the count is reported, so a flake's rate is visible. Unfixed, a run costs up
# to BOT_FRAMES/60 seconds of wall time, so a large N takes minutes; keep a
# foreground call under the 10-minute cap, or run it in the background.
#
# SEEDS is a word list of SEED[:START_FLOOR[:RUN_FLOORS]] entries. A part left
# out takes the global START_FLOOR / RUN_FLOORS, so "42 2:3 1:1:4" plays seed 42
# and seed 2 from START_FLOOR for RUN_FLOORS, then seed 1 from floor 1 for four
# floors. The defaults carry the two #459 repros: seed 2 from floor 3, and seed
# 1 from floor 1 for four floors, both of which once stuck navigating.
set -euo pipefail

GAMEPLAY_REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GAMEPLAY_GODOT="${GODOT:-godot}"
GAMEPLAY_WORLD="${WORLD:-world-1}"
GAMEPLAY_START_FLOOR="${START_FLOOR:-3}"
GAMEPLAY_RUN_FLOORS="${RUN_FLOORS:-1}"
GAMEPLAY_BOT_FRAMES="${BOT_FRAMES:-6000}"
GAMEPLAY_BOT_SEED="${BOT_SEED:-1}"
GAMEPLAY_MAX_STATS="${MAX_STATS:-strength}"
GAMEPLAY_MAX_FPS="${MAX_FPS:-0}"
# An empty FIXED_FPS means the default 60, on purpose: the leg that omits
# --fixed-fps is the unfixed pair below, never the main replay.
GAMEPLAY_FIXED_FPS="${FIXED_FPS:-60}"
# Unlike FIXED_FPS, an empty FIXED_FPS_ALT (or 0) disables the alternate leg.
GAMEPLAY_FIXED_FPS_ALT="${FIXED_FPS_ALT-30}"
GAMEPLAY_SEEDS="${SEEDS:-42 43 2 1:1:4}"
GAMEPLAY_REPLAY="${REPLAY:-1}"
GAMEPLAY_REPEAT="${GAMEPLAY_REPEAT:-2}"
# Godot's user:// is per worktree, so two checkouts' runs don't share it (#898).
# shellcheck source=scripts/lib/godot_user_dir.sh
. "${GAMEPLAY_REPO_ROOT}/scripts/lib/godot_user_dir.sh"
GAMEPLAY_DATA_HOME="$(isekai_godot_data_home "${GAMEPLAY_REPO_ROOT}")"

case "${GAMEPLAY_REPEAT}" in
  '' | *[!0-9]* | 0)
    echo "gameplay-test: GAMEPLAY_REPEAT must be a positive integer, got '${GAMEPLAY_REPEAT}'" >&2
    exit 2
    ;;
  *) ;;
esac

gameplay_positive_int='^[1-9][0-9]*$'
gameplay_floor_int='^(0|[1-9][0-9]*)$'

# FIXED_FPS=0 would otherwise reach Godot as --fixed-fps 0 and silently run
# the "fixed" leg on real elapsed time.
if ! [[ "${GAMEPLAY_FIXED_FPS}" =~ ${gameplay_positive_int} ]]; then
  echo "gameplay-test: FIXED_FPS must be a positive integer, got '${GAMEPLAY_FIXED_FPS}'" >&2
  exit 2
fi
if [ "${GAMEPLAY_FIXED_FPS_ALT}" = "0" ]; then
  GAMEPLAY_FIXED_FPS_ALT=""
fi
if [ -n "${GAMEPLAY_FIXED_FPS_ALT}" ] &&
  ! [[ "${GAMEPLAY_FIXED_FPS_ALT}" =~ ${gameplay_positive_int} ]]; then
  echo "gameplay-test: FIXED_FPS_ALT must be a positive integer, empty or 0, got '${GAMEPLAY_FIXED_FPS_ALT}'" >&2
  exit 2
fi

# Splits one SEEDS entry into GAMEPLAY_ENTRY_SEED, GAMEPLAY_ENTRY_START_FLOOR and
# GAMEPLAY_ENTRY_RUN_FLOORS, falling back to the globals for a missing part.
gameplay_parse_entry() {
  local gameplay_entry="$1"
  local gameplay_parts=()
  IFS=':' read -r -a gameplay_parts <<< "${gameplay_entry}"
  if [ "${#gameplay_parts[@]}" -lt 1 ] || [ "${#gameplay_parts[@]}" -gt 3 ]; then
    echo "gameplay-test: SEEDS entry '${gameplay_entry}' is not SEED[:START_FLOOR[:RUN_FLOORS]]" >&2
    exit 2
  fi
  GAMEPLAY_ENTRY_SEED="${gameplay_parts[0]}"
  GAMEPLAY_ENTRY_START_FLOOR="${gameplay_parts[1]:-${GAMEPLAY_START_FLOOR}}"
  GAMEPLAY_ENTRY_RUN_FLOORS="${gameplay_parts[2]:-${GAMEPLAY_RUN_FLOORS}}"
  if ! [[ "${GAMEPLAY_ENTRY_SEED}" =~ ${gameplay_floor_int} ]] ||
    ! [[ "${GAMEPLAY_ENTRY_START_FLOOR}" =~ ${gameplay_floor_int} ]] ||
    ! [[ "${GAMEPLAY_ENTRY_RUN_FLOORS}" =~ ${gameplay_positive_int} ]]; then
    echo "gameplay-test: SEEDS entry '${gameplay_entry}' is not SEED[:START_FLOOR[:RUN_FLOORS]]" >&2
    exit 2
  fi
}

# The fourth argument is the --fixed-fps value; empty omits the flag entirely.
gameplay_run_once() {
  local gameplay_seed="$1"
  local gameplay_start_floor="$2"
  local gameplay_run_floors="$3"
  local gameplay_fixed_fps="$4"
  local gameplay_fps_args=()
  local gameplay_output
  local gameplay_result
  local gameplay_reactions
  local gameplay_signature

  if [ -n "${gameplay_fixed_fps}" ]; then
    gameplay_fps_args=(--fixed-fps "${gameplay_fixed_fps}")
  fi
  echo "gameplay-test: seed=${gameplay_seed} start=${gameplay_start_floor} floors=${gameplay_run_floors} fixed-fps=${gameplay_fixed_fps:-omitted}"
  if ! gameplay_output="$(
    cd "${GAMEPLAY_REPO_ROOT}" &&
    env XDG_DATA_HOME="${GAMEPLAY_DATA_HOME}" "${GAMEPLAY_GODOT}" --headless --path game \
      --max-fps "${GAMEPLAY_MAX_FPS}" \
      "${gameplay_fps_args[@]}" \
      -- \
      --server \
      --port=0 \
      --bot=full-run \
      "--bot-frames=${GAMEPLAY_BOT_FRAMES}" \
      "--bot-seed=${GAMEPLAY_BOT_SEED}" \
      "--max=${GAMEPLAY_MAX_STATS}" \
      "--floor=${gameplay_start_floor}" \
      "--run-floors=${gameplay_run_floors}" \
      "--seed=${gameplay_seed}" \
      "--world=${GAMEPLAY_WORLD}" \
      2>&1
  )"; then
    printf '%s\n' "${gameplay_output}"
    echo "gameplay-test: Godot run failed for seed ${gameplay_seed}" >&2
    return 1
  fi
  printf '%s\n' "${gameplay_output}"

  gameplay_result="$(
    printf '%s\n' "${gameplay_output}" |
      sed -n 's/^FULL_RUN_RESULT //p' |
      tail -n 1
  )"
  if [ -z "${gameplay_result}" ]; then
    echo "gameplay-test: no FULL_RUN_RESULT for seed ${gameplay_seed}" >&2
    return 1
  fi

  # What driven bodies drew against strikes (RFC 0020 B1), in order. The result
  # line holds no combat outcome, so without these a diverging draw would pass.
  # Zero is not a failure: a short run may legitimately draw none.
  gameplay_reactions="$(
    grep -E '^event: (enemy|npc):[^ ]* (dodge|block|parry) ' <<< "${gameplay_output}" || true
  )"

  # The result goes in by file descriptor: it lists every plain strike (#1282), and
  # Linux caps one argument at 128 KiB.
  gameplay_signature="$(
    python3 - <(printf '%s' "${gameplay_result}") "${gameplay_seed}" \
      "${gameplay_start_floor}" "${gameplay_run_floors}" "${gameplay_reactions}" <<'PY'
import hashlib
import json
import sys

with open(sys.argv[1]) as handle:
    result = json.load(handle)
expected_seed = int(sys.argv[2])
expected_start_floor = int(sys.argv[3])
expected_floors = int(sys.argv[4])
reactions = sys.argv[5]

if result.get("status") != "passed":
    raise SystemExit(f"gameplay result was not passed: {result}")
if result.get("seed") != expected_seed:
    raise SystemExit(f"unexpected run seed: {result.get('seed')}")
if result.get("start_floor") != expected_start_floor:
    raise SystemExit(f"unexpected start floor: {result.get('start_floor')}")
if result.get("floors") != expected_floors:
    raise SystemExit(f"expected {expected_floors} cleared floor(s): {result.get('floors')}")

# Physics frame counts can vary slightly with an uncapped headless process. The
# gameplay decisions and route are the deterministic replay contract.
signature = {
    key: result.get(key)
    for key in (
        "status",
        "seed",
        "start_floor",
        "floors",
        "target_floors",
        "deaths",
        "events",
        "event_choices",
        "level_ups",
        "upgrades",
        "path",
    )
}
signature["reactions"] = len(reactions.splitlines())
signature["reactions_sha256"] = hashlib.sha256(reactions.encode()).hexdigest()
print(json.dumps(signature, sort_keys=True, separators=(",", ":")))
PY
  )"
  echo "gameplay-test: signature seed=${gameplay_seed} fixed-fps=${gameplay_fixed_fps:-omitted} ${gameplay_signature}"
  GAMEPLAY_LAST_SIGNATURE="${gameplay_signature}"
}

GAMEPLAY_LAST_SIGNATURE=""
GAMEPLAY_ENTRY_SEED=""
GAMEPLAY_ENTRY_START_FLOOR=""
GAMEPLAY_ENTRY_RUN_FLOORS=""
read -r -a gameplay_seed_list <<< "${GAMEPLAY_SEEDS}"
if [ "${#gameplay_seed_list[@]}" -eq 0 ]; then
  echo "gameplay-test: SEEDS is empty" >&2
  exit 2
fi
# One seed, not every seed, pays for the unfixed pair: it doubles that seed's
# runs, and one seed is enough to catch a decision that reads the wall clock.
gameplay_unfixed_entry="${gameplay_seed_list[0]}"
for gameplay_entry in "${gameplay_seed_list[@]}"; do
  gameplay_parse_entry "${gameplay_entry}"
  gameplay_seed="${GAMEPLAY_ENTRY_SEED}"
  gameplay_start_floor="${GAMEPLAY_ENTRY_START_FLOOR}"
  gameplay_run_floors="${GAMEPLAY_ENTRY_RUN_FLOORS}"
  gameplay_run_once "${gameplay_seed}" "${gameplay_start_floor}" "${gameplay_run_floors}" \
    "${GAMEPLAY_FIXED_FPS}"
  gameplay_first_signature="${GAMEPLAY_LAST_SIGNATURE}"
  if [ "${GAMEPLAY_REPLAY}" = "1" ]; then
    gameplay_run_once "${gameplay_seed}" "${gameplay_start_floor}" "${gameplay_run_floors}" \
      "${GAMEPLAY_FIXED_FPS}"
    if [ "${GAMEPLAY_LAST_SIGNATURE}" != "${gameplay_first_signature}" ]; then
      echo "gameplay-test: replay diverged for seed ${gameplay_entry} at --fixed-fps ${GAMEPLAY_FIXED_FPS}" >&2
      exit 1
    fi
    echo "gameplay-test: replay matched for seed ${gameplay_entry} at --fixed-fps ${GAMEPLAY_FIXED_FPS}"
    if [ -n "${GAMEPLAY_FIXED_FPS_ALT}" ] && [ "${GAMEPLAY_FIXED_FPS_ALT}" != "${GAMEPLAY_FIXED_FPS}" ]; then
      gameplay_run_once "${gameplay_seed}" "${gameplay_start_floor}" "${gameplay_run_floors}" \
        "${GAMEPLAY_FIXED_FPS_ALT}"
      if [ "${GAMEPLAY_LAST_SIGNATURE}" != "${gameplay_first_signature}" ]; then
        echo "gameplay-test: seed ${gameplay_entry} played differently at --fixed-fps ${GAMEPLAY_FIXED_FPS} and ${GAMEPLAY_FIXED_FPS_ALT}" >&2
        echo "  fixed ${GAMEPLAY_FIXED_FPS}: ${gameplay_first_signature}" >&2
        echo "  fixed ${GAMEPLAY_FIXED_FPS_ALT}: ${GAMEPLAY_LAST_SIGNATURE}" >&2
        exit 1
      fi
      echo "gameplay-test: seed ${gameplay_entry} matched at --fixed-fps ${GAMEPLAY_FIXED_FPS} and ${GAMEPLAY_FIXED_FPS_ALT}"
    fi
    if [ "${gameplay_entry}" = "${gameplay_unfixed_entry}" ]; then
      gameplay_run_once "${gameplay_seed}" "${gameplay_start_floor}" "${gameplay_run_floors}" ""
      gameplay_unfixed_signature="${GAMEPLAY_LAST_SIGNATURE}"
      gameplay_unfixed_identical=1
      for ((gameplay_run = 2; gameplay_run <= GAMEPLAY_REPEAT; gameplay_run++)); do
        gameplay_run_once "${gameplay_seed}" "${gameplay_start_floor}" "${gameplay_run_floors}" ""
        if [ "${GAMEPLAY_LAST_SIGNATURE}" = "${gameplay_unfixed_signature}" ]; then
          gameplay_unfixed_identical=$((gameplay_unfixed_identical + 1))
        else
          echo "gameplay-test: unfixed run ${gameplay_run}/${GAMEPLAY_REPEAT} diverged from run 1 for seed ${gameplay_entry}" >&2
          echo "  run 1: ${gameplay_unfixed_signature}" >&2
          echo "  run ${gameplay_run}: ${GAMEPLAY_LAST_SIGNATURE}" >&2
        fi
      done
      if [ "${gameplay_unfixed_identical}" -ne "${GAMEPLAY_REPEAT}" ]; then
        echo "gameplay-test: replay diverged for seed ${gameplay_entry} without --fixed-fps (${gameplay_unfixed_identical} of ${GAMEPLAY_REPEAT} identical)" >&2
        exit 1
      fi
      echo "gameplay-test: replay matched for seed ${gameplay_entry} without --fixed-fps (${gameplay_unfixed_identical} of ${GAMEPLAY_REPEAT} identical)"
      if [ "${gameplay_unfixed_signature}" != "${gameplay_first_signature}" ]; then
        echo "gameplay-test: seed ${gameplay_entry} played differently with and without --fixed-fps" >&2
        echo "  fixed:   ${gameplay_first_signature}" >&2
        echo "  omitted: ${gameplay_unfixed_signature}" >&2
        exit 1
      fi
      echo "gameplay-test: seed ${gameplay_entry} matched with and without --fixed-fps"
    fi
  fi
done

echo "gameplay-test: all seeds passed"
