#!/usr/bin/env bash
# Run the game's gdUnit4 suites the only way that is reliable from a fresh
# checkout: import the project first so class_name scripts resolve, then run
# the command-line tool with --ignoreHeadlessMode so it exits under --headless.
#
# With no arguments every tracked suite runs, in `git ls-files` order (#232):
# a bare `-a tests` directory scan picks up untracked scratch suites and
# follows whatever order the filesystem returns, so two checkouts of the same
# commit could run different suites in a different order. Any arguments
# replace that selection, so a single suite is
# `scripts/game-tests.sh -a tests/test_solo_run.gd`.
#
# `--reverse` runs the same tracked suites in the opposite order. The
# viewport's input-handled flag is process-wide, so a suite that leaks it
# fails whichever suite runs next rather than itself (#151); reversing the order
# puts a different suite there and makes an order-dependent leak reproducible.
#
# An empty tracked-suite list (run outside a git checkout, say) exits 2 rather
# than letting gdUnit4 discover nothing and exit 0.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GODOT="${GODOT:-godot}"
# gdUnit4's `user://tmp` is per worktree, so two checkouts' runs don't share it
# (#898).
# shellcheck source=scripts/lib/godot_user_dir.sh
. "${REPO_ROOT}/scripts/lib/godot_user_dir.sh"
GODOT_DATA_HOME="$(isekai_godot_data_home "${REPO_ROOT}")"

REVERSE=0
if [ "${1:-}" = "--reverse" ]; then
  REVERSE=1
  shift
  if [ "$#" -ne 0 ]; then
    echo "game-tests.sh: --reverse selects every suite and takes no other arguments" >&2
    exit 2
  fi
fi

if [ "$#" -eq 0 ]; then
  # `-a` accumulates, and its paths resolve against the Godot project root
  # rather than the repo root -- a repo-root-relative path finds nothing and
  # still exits 0. Tracked files only, so an untracked scratch suite cannot
  # change what a run covers.
  while read -r suite; do
    set -- "$@" -a "${suite}"
  done < <(
    git -C "${REPO_ROOT}" ls-files -- 'game/tests/*.gd' ':!game/tests/test_support.gd' ':!game/tests/paced_event.gd' ':!game/tests/node_loopback.gd' ':!game/tests/net_loopback.gd' ':!game/tests/wipe_loopback.gd' ':!game/tests/link_support.gd' ':!game/tests/stalled_server.gd' ':!game/tests/contract_fixtures.gd' ':!game/tests/floor_fixtures.gd' ':!game/tests/source_sweep.gd' ':!game/tests/ledger_support.gd' ':!game/tests/effect_support.gd' ':!game/tests/refund_support.gd' ':!game/tests/momentum_support.gd' ':!game/tests/status_support.gd' ':!game/tests/clash_support.gd' |
      sed 's#^game/##' |
      if [ "${REVERSE}" -eq 1 ]; then tac; else cat; fi
  )
  if [ "$#" -eq 0 ]; then
    echo "game-tests.sh: no tracked suites found under game/tests" >&2
    exit 2
  fi
fi

env XDG_DATA_HOME="${GODOT_DATA_HOME}" "${GODOT}" --headless --path "${REPO_ROOT}/game" \
  --import >/dev/null 2>&1 || true

exec env XDG_DATA_HOME="${GODOT_DATA_HOME}" "${GODOT}" --headless --path "${REPO_ROOT}/game" \
  -s res://addons/gdUnit4/bin/GdUnitCmdTool.gd --ignoreHeadlessMode "$@"
