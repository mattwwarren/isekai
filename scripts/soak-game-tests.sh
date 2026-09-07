#!/usr/bin/env bash
# Runs the gdUnit4 headless suite RUNS times under `nice -n 19`, to catch a
# flake that only shows up over many runs (#96) before it reaches CI.
#
# CI (.github/workflows/ci.yml) runs the suite once per push; this is the
# human-facing tool for chasing a specific flake ahead of a push, not a CI
# step. Foreground only -- see CLAUDE.md's --ignoreHeadlessMode warning about
# backgrounding this runner.
set -euo pipefail

RUNS="${1:-20}"
SUITE="${2:-tests}"

for ((run = 1; run <= RUNS; run++)); do
  echo "=== soak run ${run}/${RUNS} (suite: ${SUITE}) ==="
  if ! nice -n 19 godot --headless --path game \
      -s res://addons/gdUnit4/bin/GdUnitCmdTool.gd --ignoreHeadlessMode -a "${SUITE}"; then
    echo "soak-game-tests: run ${run} failed" >&2
    exit 1
  fi
done

echo "soak-game-tests: ${RUNS} runs passed"
