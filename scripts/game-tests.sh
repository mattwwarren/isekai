#!/usr/bin/env bash
# Run the game's gdUnit4 suites the only way that is reliable from a fresh
# checkout: import the project first so class_name scripts resolve, then run
# the command-line tool with --ignoreHeadlessMode so it exits under --headless.
# Any arguments replace the default "-a tests" selection, so a single suite is
# `scripts/game-tests.sh -a tests/test_solo_run.gd`.
#
# `--reverse` runs every suite in the opposite of the default directory order.
# The viewport's input-handled flag is process-wide, so a suite that leaks it
# fails whichever suite runs next rather than itself (#151); reversing the order
# puts a different suite there and makes an order-dependent leak reproducible.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GODOT="${GODOT:-godot}"

REVERSE=0
if [ "${1:-}" = "--reverse" ]; then
  REVERSE=1
  shift
fi

"${GODOT}" --headless --path "${REPO_ROOT}/game" --import >/dev/null 2>&1 || true

if [ "${REVERSE}" -eq 1 ]; then
  if [ "$#" -ne 0 ]; then
    echo "game-tests.sh: --reverse selects every suite and takes no other arguments" >&2
    exit 2
  fi
  # `-a` accumulates, and its paths resolve against the Godot project root
  # rather than the repo root -- a repo-root-relative path finds nothing and
  # still exits 0. Tracked files only, so an untracked scratch suite cannot
  # change what a reversed run covers.
  while read -r suite; do
    set -- "$@" -a "${suite}"
  done < <(
    git -C "${REPO_ROOT}" ls-files -- 'game/tests/*.gd' ':!game/tests/test_support.gd' |
      sed 's#^game/##' | tac
  )
elif [ "$#" -eq 0 ]; then
  set -- -a tests
fi

exec "${GODOT}" --headless --path "${REPO_ROOT}/game" \
  -s res://addons/gdUnit4/bin/GdUnitCmdTool.gd --ignoreHeadlessMode "$@"
