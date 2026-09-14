#!/usr/bin/env bash
# Run the game's gdUnit4 suites the only way that is reliable from a fresh
# checkout: import the project first so class_name scripts resolve, then run
# the command-line tool with --ignoreHeadlessMode so it exits under --headless.
# Any arguments replace the default "-a tests" selection, so a single suite is
# `scripts/game-tests.sh -a tests/test_solo_run.gd`.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GODOT="${GODOT:-godot}"

"${GODOT}" --headless --path "${REPO_ROOT}/game" --import >/dev/null 2>&1 || true

if [ "$#" -eq 0 ]; then
  set -- -a tests
fi

exec "${GODOT}" --headless --path "${REPO_ROOT}/game" \
  -s res://addons/gdUnit4/bin/GdUnitCmdTool.gd --ignoreHeadlessMode "$@"
