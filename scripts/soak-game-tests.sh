#!/usr/bin/env bash
# Runs the gdUnit4 headless suite RUNS times under `nice -n 19`, to catch a
# flake that only shows up over many runs (#96) before it reaches CI.
#
# CI (.github/workflows/ci.yml) runs the suite once per push; this is the
# human-facing tool for chasing a specific flake ahead of a push, not a CI
# step. Foreground only -- see CLAUDE.md's --ignoreHeadlessMode warning about
# backgrounding this runner.
#
# Runs against this checkout's game/ from any cwd, with a per-worktree Godot
# user data dir so gdUnit4's user://tmp is not shared with other checkouts
# (#898). GODOT picks the binary (default `godot`).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GODOT="${GODOT:-godot}"
# shellcheck source=scripts/lib/godot_user_dir.sh
. "${REPO_ROOT}/scripts/lib/godot_user_dir.sh"
GODOT_DATA_HOME="$(isekai_godot_data_home "${REPO_ROOT}")"

RUNS="${1:-20}"
SUITE="${2:-tests}"

for ((run = 1; run <= RUNS; run++)); do
  echo "=== soak run ${run}/${RUNS} (suite: ${SUITE}) ==="
  if ! nice -n 19 env XDG_DATA_HOME="${GODOT_DATA_HOME}" "${GODOT}" --headless --path "${REPO_ROOT}/game" \
      -s res://addons/gdUnit4/bin/GdUnitCmdTool.gd --ignoreHeadlessMode -a "${SUITE}"; then
    echo "soak-game-tests: run ${run} failed" >&2
    exit 1
  fi
done

echo "soak-game-tests: ${RUNS} runs passed"
