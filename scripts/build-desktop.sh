#!/usr/bin/env bash
set -euo pipefail

if [[ $# -gt 1 ]]; then
	printf 'usage: %s [OUTPUT_DIRECTORY]\n' "${0##*/}" >&2
	exit 2
fi

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
output_dir="${1:-${repo_root}/builds}"
if [[ "${output_dir}" != /* ]]; then
	output_dir="${PWD}/${output_dir}"
fi
mkdir -p "${output_dir}"

"${repo_root}/scripts/export-godot.sh" "Linux" "${output_dir}/isekai-linux.x86_64"
"${repo_root}/scripts/export-godot.sh" "Windows Desktop" "${output_dir}/isekai-windows.exe"

license_dir="${output_dir}/licenses"
mkdir -p "${license_dir}"
cp "${repo_root}/game/assets/fonts/Inter-OFL.txt" "${license_dir}/Inter-OFL.txt"
cp "${repo_root}/game/assets/fonts/SourceSerif4-OFL.txt" "${license_dir}/SourceSerif4-OFL.txt"
cp "${repo_root}/game/licenses/godot.txt" "${license_dir}/godot.txt"
cp "${repo_root}/game/addons/gdUnit4/LICENSE" "${license_dir}/gdUnit4-LICENSE.txt"

printf 'desktop builds written to %s\n' "${output_dir}"
