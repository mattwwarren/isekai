#!/usr/bin/env bash
# A per-worktree Godot user data dir for the headless test launchers (#898).
#
# Godot resolves `user://` to `$XDG_DATA_HOME/godot/app_userdata/isekai`, and
# gdUnit4 keeps its scratch files in `user://tmp`. Every checkout on a machine
# shared that one dir, so two worktrees running their suites at once wiped each
# other's files and flaked. The launchers pass the dir printed here to Godot as
# `env XDG_DATA_HOME=... godot ...`, scoped to the godot command and never
# exported, so uv and everything else keeps the user's real data dir.
#
# One dir per worktree, not per invocation: two concurrent runs inside the same
# worktree still share it.
#
# ISEKAI_GODOT_DATA_HOME=<dir> overrides the choice;
# ISEKAI_GODOT_DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}" restores the
# shared real dir. Sourced by scripts/game-tests.sh, gameplay-test.sh,
# loop-test.sh, soak-game-tests.sh and ci-local.sh.

# Prints the XDG_DATA_HOME for Godot runs from the checkout at $1 (default
# $PWD). In a git checkout that is `isekai-godot-data` inside the worktree's
# own git dir: never tracked, never in the working tree, and removed by
# `git worktree remove`. Outside git (a source tarball) it falls back to a
# TMPDIR path keyed on the checkout's path. Never fails.
isekai_godot_data_home() {
  local root="${1:-${PWD}}"
  local dir=""

  if [ -n "${ISEKAI_GODOT_DATA_HOME:-}" ]; then
    printf '%s\n' "${ISEKAI_GODOT_DATA_HOME}"
    return 0
  fi
  dir="$(git -C "${root}" rev-parse --path-format=absolute \
    --git-path isekai-godot-data 2>/dev/null)" || dir=""
  if [ -z "${dir}" ]; then
    dir="${TMPDIR:-/tmp}/isekai-godot-data-$(id -u)-$(printf '%s' "${root}" | cksum | cut -d' ' -f1)"
  fi
  printf '%s\n' "${dir}"
}
