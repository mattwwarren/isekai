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
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
output_parent="$(dirname "$2")"
mkdir -p "${output_parent}"
output_parent="$(cd "${output_parent}" && pwd)"
output="${output_parent}/$(basename "$2")"

export_once() {
	"${godot_bin}" --headless --path "${repo_root}/game" --export-release "${preset}" "${output}"
}

verify_output() {
	if [[ ! -s "${output}" ]]; then
		printf 'Godot reported success but did not create %s\n' "${output}" >&2
		exit 1
	fi

	if [[ "${preset}" == "Linux" ]]; then
		chmod +x "${output}"
	fi
}

set +e
export_once
status=$?
set -e

if [[ "${status}" -eq 0 ]]; then
  verify_output
  exit 0
fi

if [[ "${status}" -ne 134 ]]; then
  exit "${status}"
fi

printf 'Godot aborted during the first clean export; retrying %s\n' "${preset}" >&2
export_once
verify_output
