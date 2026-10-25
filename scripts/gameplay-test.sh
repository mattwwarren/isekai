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
# twice under --fixed-fps and must produce the same signature both times, and
# the first seed is also played twice with --fixed-fps omitted, so physics
# steps on real elapsed time. Those two runs must match each other and the
# fixed-fps signature: a run is a function of its seed, not of the wall clock.
#
# GAMEPLAY_REPEAT=N plays that unfixed leg N times instead of twice (default 2).
# A race that shows in a few runs in ten slips past a pair, so soak it:
# `SEEDS=43 GAMEPLAY_REPEAT=20 scripts/gameplay-test.sh` plays seed 43 twice
# fixed, then twenty times unfixed, and fails unless all twenty match each other
# and the fixed signature. Every run is played and the count is reported, so a
# flake's rate is visible. Unfixed, a run costs up to BOT_FRAMES/60 seconds of
# wall time, so a large N takes minutes; keep a foreground call under the
# 10-minute cap, or run it in the background.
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
GAMEPLAY_FIXED_FPS="${FIXED_FPS:-60}"
GAMEPLAY_SEEDS="${SEEDS:-42 43}"
GAMEPLAY_REPLAY="${REPLAY:-1}"
GAMEPLAY_REPEAT="${GAMEPLAY_REPEAT:-2}"

case "${GAMEPLAY_REPEAT}" in
  '' | *[!0-9]* | 0)
    echo "gameplay-test: GAMEPLAY_REPEAT must be a positive integer, got '${GAMEPLAY_REPEAT}'" >&2
    exit 2
    ;;
  *) ;;
esac

# The second argument is the --fixed-fps value; empty omits the flag entirely.
gameplay_run_once() {
  local gameplay_seed="$1"
  local gameplay_fixed_fps="$2"
  local gameplay_fps_args=()
  local gameplay_output
  local gameplay_result
  local gameplay_signature

  if [ -n "${gameplay_fixed_fps}" ]; then
    gameplay_fps_args=(--fixed-fps "${gameplay_fixed_fps}")
  fi
  echo "gameplay-test: seed=${gameplay_seed} floors=${GAMEPLAY_RUN_FLOORS} fixed-fps=${gameplay_fixed_fps:-omitted}"
  if ! gameplay_output="$(
    cd "${GAMEPLAY_REPO_ROOT}" &&
    "${GAMEPLAY_GODOT}" --headless --path game \
      --max-fps "${GAMEPLAY_MAX_FPS}" \
      "${gameplay_fps_args[@]}" \
      -- \
      --server \
      --port=0 \
      --bot=full-run \
      "--bot-frames=${GAMEPLAY_BOT_FRAMES}" \
      "--bot-seed=${GAMEPLAY_BOT_SEED}" \
      "--max=${GAMEPLAY_MAX_STATS}" \
      "--floor=${GAMEPLAY_START_FLOOR}" \
      "--run-floors=${GAMEPLAY_RUN_FLOORS}" \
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

  gameplay_signature="$(
    python3 - "${gameplay_result}" "${gameplay_seed}" \
      "${GAMEPLAY_START_FLOOR}" "${GAMEPLAY_RUN_FLOORS}" <<'PY'
import json
import sys

result = json.loads(sys.argv[1])
expected_seed = int(sys.argv[2])
expected_start_floor = int(sys.argv[3])
expected_floors = int(sys.argv[4])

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
print(json.dumps(signature, sort_keys=True, separators=(",", ":")))
PY
  )"
  GAMEPLAY_LAST_SIGNATURE="${gameplay_signature}"
}

GAMEPLAY_LAST_SIGNATURE=""
read -r -a gameplay_seed_list <<< "${GAMEPLAY_SEEDS}"
# One seed, not every seed, pays for the unfixed pair: it doubles that seed's
# runs, and one seed is enough to catch a decision that reads the wall clock.
gameplay_unfixed_seed="${gameplay_seed_list[0]}"
for gameplay_seed in "${gameplay_seed_list[@]}"; do
  gameplay_run_once "${gameplay_seed}" "${GAMEPLAY_FIXED_FPS}"
  gameplay_first_signature="${GAMEPLAY_LAST_SIGNATURE}"
  if [ "${GAMEPLAY_REPLAY}" = "1" ]; then
    gameplay_run_once "${gameplay_seed}" "${GAMEPLAY_FIXED_FPS}"
    if [ "${GAMEPLAY_LAST_SIGNATURE}" != "${gameplay_first_signature}" ]; then
      echo "gameplay-test: replay diverged for seed ${gameplay_seed} at --fixed-fps ${GAMEPLAY_FIXED_FPS}" >&2
      exit 1
    fi
    echo "gameplay-test: replay matched for seed ${gameplay_seed} at --fixed-fps ${GAMEPLAY_FIXED_FPS}"
    if [ "${gameplay_seed}" = "${gameplay_unfixed_seed}" ]; then
      gameplay_run_once "${gameplay_seed}" ""
      gameplay_unfixed_signature="${GAMEPLAY_LAST_SIGNATURE}"
      gameplay_unfixed_identical=1
      for ((gameplay_run = 2; gameplay_run <= GAMEPLAY_REPEAT; gameplay_run++)); do
        gameplay_run_once "${gameplay_seed}" ""
        if [ "${GAMEPLAY_LAST_SIGNATURE}" = "${gameplay_unfixed_signature}" ]; then
          gameplay_unfixed_identical=$((gameplay_unfixed_identical + 1))
        else
          echo "gameplay-test: unfixed run ${gameplay_run}/${GAMEPLAY_REPEAT} diverged from run 1 for seed ${gameplay_seed}" >&2
          echo "  run 1: ${gameplay_unfixed_signature}" >&2
          echo "  run ${gameplay_run}: ${GAMEPLAY_LAST_SIGNATURE}" >&2
        fi
      done
      if [ "${gameplay_unfixed_identical}" -ne "${GAMEPLAY_REPEAT}" ]; then
        echo "gameplay-test: replay diverged for seed ${gameplay_seed} without --fixed-fps (${gameplay_unfixed_identical} of ${GAMEPLAY_REPEAT} identical)" >&2
        exit 1
      fi
      echo "gameplay-test: replay matched for seed ${gameplay_seed} without --fixed-fps (${gameplay_unfixed_identical} of ${GAMEPLAY_REPEAT} identical)"
      if [ "${gameplay_unfixed_signature}" != "${gameplay_first_signature}" ]; then
        echo "gameplay-test: seed ${gameplay_seed} played differently with and without --fixed-fps" >&2
        echo "  fixed:   ${gameplay_first_signature}" >&2
        echo "  omitted: ${gameplay_unfixed_signature}" >&2
        exit 1
      fi
      echo "gameplay-test: seed ${gameplay_seed} matched with and without --fixed-fps"
    fi
  fi
done

echo "gameplay-test: all seeds passed"
