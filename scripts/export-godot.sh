#!/usr/bin/env bash
# Godot 4.7.2 can abort once while initializing a clean headless export cache.
# Retry only that specific crash; ordinary export failures must stay visible.
set -euo pipefail

if [[ $# -ne 2 ]]; then
  printf 'usage: %s PRESET OUTPUT\n' "${0##*/}" >&2
  exit 2
fi

godot_bin="${GODOT:-godot}"
preset="$1"
output="$2"

set +e
"${godot_bin}" --headless --path game --export-release "${preset}" "${output}"
status=$?
set -e

if [[ "${status}" -eq 0 ]]; then
  if [[ ! -s "${output}" ]]; then
    printf 'Godot reported success but did not create %s\n' "${output}" >&2
    exit 1
  fi
  exit 0
fi

if [[ "${status}" -ne 134 ]]; then
  exit "${status}"
fi

printf 'Godot aborted during the first clean export; retrying %s\n' "${preset}" >&2
"${godot_bin}" --headless --path game --export-release "${preset}" "${output}"

if [[ ! -s "${output}" ]]; then
  printf 'Godot reported success but did not create %s\n' "${output}" >&2
  exit 1
fi
