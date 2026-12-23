#!/usr/bin/env bash
set -euo pipefail

if [[ $# -gt 2 || ( $# -ge 1 && "$1" != "debug" ) ]]; then
	printf 'usage: %s [debug] [OUTPUT_APK]\n' "${0##*/}" >&2
	exit 2
fi

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
godot_bin="${GODOT:-godot}"
output="${2:-${repo_root}/builds/isekai-debug.apk}"
if [[ "${output}" != /* ]]; then
	output="${PWD}/${output}"
fi
output_parent="$(dirname "${output}")"
mkdir -p "${output_parent}"
output_parent="$(cd "${output_parent}" && pwd)"
output="${output_parent}/$(basename "${output}")"

sdk_path="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-}}"
if [[ -z "${sdk_path}" ]]; then
	printf 'Android SDK is not configured; set ANDROID_SDK_ROOT or ANDROID_HOME.\n' >&2
	exit 1
fi
if [[ ! -x "${sdk_path}/platform-tools/adb" ]]; then
	printf 'Android SDK is missing platform-tools/adb: %s\n' "${sdk_path}" >&2
	exit 1
fi
build_tools=""
for candidate in "${sdk_path}"/build-tools/*; do
	if [[ -x "${candidate}/apksigner" ]]; then
		build_tools="${candidate}"
	fi
done
if [[ -z "${build_tools}" ]]; then
	printf 'Android SDK is missing build-tools/apksigner: %s\n' "${sdk_path}" >&2
	exit 1
fi

java_home="${JAVA_HOME:-}"
if [[ -z "${java_home}" ]]; then
	java_bin="$(command -v java || true)"
	if [[ -n "${java_bin}" ]]; then
		java_home="$(dirname "$(dirname "$(readlink -f "${java_bin}")")")"
	fi
fi
if [[ -z "${java_home}" || ! -x "${java_home}/bin/java" ]]; then
	printf 'Java SDK is not configured; set JAVA_HOME.\n' >&2
	exit 1
fi

template_dir="${XDG_DATA_HOME:-${HOME}/.local/share}/godot/export_templates/4.7.2.stable"
if [[ ! -s "${template_dir}/android_debug.apk" ]]; then
	printf 'Godot Android debug template is missing: %s/android_debug.apk\n' "${template_dir}" >&2
	exit 1
fi

config_root="$(mktemp -d "${TMPDIR:-/tmp}/isekai-godot-config.XXXXXX")"
default_keystore_dir="${XDG_CACHE_HOME:-${HOME}/.cache}/isekai"
keystore="${GODOT_ANDROID_KEYSTORE_DEBUG_PATH:-${default_keystore_dir}/android-debug.keystore}"
keystore_user="${GODOT_ANDROID_KEYSTORE_DEBUG_USER:-androiddebugkey}"
keystore_password="${GODOT_ANDROID_KEYSTORE_DEBUG_PASSWORD:-android}"
trap 'rm -rf "${config_root}"' EXIT

if [[ ! -s "${keystore}" ]]; then
	if ! command -v keytool >/dev/null 2>&1; then
		printf 'keytool is required to create the debug keystore.\n' >&2
		exit 1
	fi
	mkdir -p "$(dirname "${keystore}")"
	keytool -genkeypair -noprompt \
		-keystore "${keystore}" -storepass "${keystore_password}" \
		-alias "${keystore_user}" -keypass "${keystore_password}" \
		-dname 'CN=Android Debug,O=isekai,C=US' -validity 10000 \
		-keyalg RSA -keysize 2048
fi

settings_dir="${config_root}/godot"
mkdir -p "${settings_dir}"
settings_file="${settings_dir}/editor_settings-4.7.tres"
printf '%s\n' \
	'[gd_resource type="EditorSettings" format=3]' \
	'' \
	'[resource]' \
	"export/android/debug_keystore = \"${keystore}\"" \
	"export/android/debug_keystore_user = \"${keystore_user}\"" \
	"export/android/debug_keystore_pass = \"${keystore_password}\"" \
	"export/android/java_sdk_path = \"${java_home}\"" \
	"export/android/android_sdk_path = \"${sdk_path}\"" \
	> "${settings_file}"

export_once() {
	XDG_CONFIG_HOME="${config_root}" \
		ANDROID_SDK_ROOT="${sdk_path}" \
		JAVA_HOME="${java_home}" \
		GODOT_ANDROID_KEYSTORE_DEBUG_PATH="${keystore}" \
		GODOT_ANDROID_KEYSTORE_DEBUG_USER="${keystore_user}" \
		GODOT_ANDROID_KEYSTORE_DEBUG_PASSWORD="${keystore_password}" \
		"${godot_bin}" --headless --path "${repo_root}/game" --export-debug "Android" "${output}"
}

# Godot 4.7.2 can abort on a clean headless export (see export-godot.sh).
# Retry only that exit code; ordinary export failures must stay visible.
set +e
export_once
status=$?
set -e

if [[ "${status}" -ne 0 ]]; then
	if [[ "${status}" -ne 134 ]]; then
		exit "${status}"
	fi
	printf 'Godot aborted during the first clean Android export; retrying\n' >&2
	rm -f "${output}"
	export_once
fi

unzip -t "${output}" >/dev/null
"${build_tools}/apksigner" verify "${output}"
printf 'Android debug build written to %s\n' "${output}"
