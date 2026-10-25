#!/usr/bin/env bash
# Plays the same bounded deterministic run RUNS times and fails if any signature
# differs from run 1 (D-WALL: a run is a pure function of its seed). The soak
# twin of scripts/gameplay-test.sh (D-TEST).
#
# gameplay-test.sh plays the unfixed-fps pair for its first seed only, so a
# race that shows up in a few runs in ten, or on another seed, slips past it.
# This script spends RUNS runs on one seed, plays every run, and exits 1 at the
# end if any signature differed from run 1. FIXED_FPS defaults to empty, which
# omits --fixed-fps so physics steps on real elapsed time -- the leg that
# exposed the bot ticking on the variable-rate `_process` (#829). Set it to 60
# or 30 to soak a fixed-fps leg or to capture a baseline signature.
#
# Not a CI step. A one-floor run costs about frames/60 seconds of wall time
# when unfixed, so RUNS=20 takes minutes; keep each invocation under the
# 10-minute foreground cap or run it in chunks. BOT_FRAMES bounds each run.
#
# The run command, the FULL_RUN_RESULT extraction and the signature keys mirror
# gameplay_run_once in gameplay-test.sh; keep the two in step until the soak is
# folded into it.
set -euo pipefail

SOAK_REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOAK_GODOT="${GODOT:-godot}"
SOAK_WORLD="${WORLD:-world-1}"
SOAK_SEED="${SEED:-43}"
SOAK_START_FLOOR="${START_FLOOR:-3}"
SOAK_RUN_FLOORS="${RUN_FLOORS:-1}"
SOAK_RUNS="${RUNS:-20}"
SOAK_BOT_FRAMES="${BOT_FRAMES:-6000}"
SOAK_BOT_SEED="${BOT_SEED:-1}"
SOAK_MAX_STATS="${MAX_STATS:-strength}"
SOAK_MAX_FPS="${MAX_FPS:-0}"
SOAK_FIXED_FPS="${FIXED_FPS:-}"

soak_fps_args=()
if [ -n "${SOAK_FIXED_FPS}" ]; then
  soak_fps_args=(--fixed-fps "${SOAK_FIXED_FPS}")
fi

# Prints one line "<signature>\t<path>\t<frames>" for the run's result.
soak_summarise() {
  python3 - "$1" "${SOAK_SEED}" "${SOAK_START_FLOOR}" "${SOAK_RUN_FLOORS}" <<'PY'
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
print(
    json.dumps(signature, sort_keys=True, separators=(",", ":"))
    + "\t"
    + json.dumps(result.get("path"), separators=(",", ":"))
    + "\t"
    + str(result.get("frames"))
)
PY
}

echo "gameplay-soak: seed=${SOAK_SEED} start-floor=${SOAK_START_FLOOR} floors=${SOAK_RUN_FLOORS} runs=${SOAK_RUNS} fixed-fps=${SOAK_FIXED_FPS:-omitted}"

soak_first_signature=""
soak_identical=0
for ((soak_run = 1; soak_run <= SOAK_RUNS; soak_run++)); do
  if ! soak_output="$(
    cd "${SOAK_REPO_ROOT}" &&
    "${SOAK_GODOT}" --headless --path game \
      --max-fps "${SOAK_MAX_FPS}" \
      "${soak_fps_args[@]}" \
      -- \
      --server \
      --port=0 \
      --bot=full-run \
      "--bot-frames=${SOAK_BOT_FRAMES}" \
      "--bot-seed=${SOAK_BOT_SEED}" \
      "--max=${SOAK_MAX_STATS}" \
      "--floor=${SOAK_START_FLOOR}" \
      "--run-floors=${SOAK_RUN_FLOORS}" \
      "--seed=${SOAK_SEED}" \
      "--world=${SOAK_WORLD}" \
      2>&1
  )"; then
    printf '%s\n' "${soak_output}"
    echo "gameplay-soak: Godot run ${soak_run} failed" >&2
    exit 1
  fi

  soak_result="$(
    printf '%s\n' "${soak_output}" |
      sed -n 's/^FULL_RUN_RESULT //p' |
      tail -n 1
  )"
  if [ -z "${soak_result}" ]; then
    printf '%s\n' "${soak_output}"
    echo "gameplay-soak: no FULL_RUN_RESULT in run ${soak_run}" >&2
    exit 1
  fi

  soak_summary="$(soak_summarise "${soak_result}")"
  IFS=$'\t' read -r soak_signature soak_path soak_frames <<< "${soak_summary}"
  echo "run ${soak_run}/${SOAK_RUNS} path=${soak_path} frames=${soak_frames} sig=${soak_signature}"

  if [ "${soak_run}" -eq 1 ]; then
    soak_first_signature="${soak_signature}"
  fi
  if [ "${soak_signature}" = "${soak_first_signature}" ]; then
    soak_identical=$((soak_identical + 1))
  else
    echo "gameplay-soak: run ${soak_run} diverged from run 1" >&2
    echo "  run 1: ${soak_first_signature}" >&2
    echo "  run ${soak_run}: ${soak_signature}" >&2
  fi
done

echo "gameplay-soak: ${soak_identical} of ${SOAK_RUNS} identical"
if [ "${soak_identical}" -ne "${SOAK_RUNS}" ]; then
  exit 1
fi
