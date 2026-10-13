#!/usr/bin/env bash
# Focused tests for the live demo's connect banner (#612).
#
# Asserts on what isekai_demo_print_banner prints, not on its source text, so
# the unquoted heredoc's expansion (variables, `\` line joins) is what is
# checked.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/demo_banner.sh
. "${REPO_ROOT}/scripts/lib/demo_banner.sh"

# The variables demo.sh has set by the time it prints the banner.
GODOT=godot
ORACLE_URL=http://127.0.0.1:8000
ORACLE_TOKEN=demo-token
MODEL_BASE_URL=http://192.168.1.50:1234/v1
WORLD=world-1
VIEWER_PORT=5174

banner="$(isekai_demo_print_banner)"

fail() {
  printf 'demo banner: %s\n--- banner ---\n%s\n' "$1" "${banner}" >&2
  exit 1
}
# Banner lines containing the fixed string $1.
lines_with() { printf '%s\n' "${banner}" | grep -F -- "$1" || true; }
# How many banner lines contain the fixed string $1.
count_lines() { printf '%s\n' "${banner}" | grep -cF -- "$1" || true; }

# The local and other-machine source-tree joins survive the move into the lib.
for expected in \
  "    godot --path game -- --connect=127.0.0.1:7777" \
  "    godot --path game -- --connect=<host-ip>:7777"; do
  printf '%s\n' "${banner}" | grep -xF -- "${expected}" >/dev/null ||
    fail "missing line: ${expected}"
done

# Every connect line keeps the -- separator: the game reads its flags only
# after it, and a --connect before it is silently ignored.
connect_count="$(count_lines '--connect=')"
[ "${connect_count}" -ge 5 ] ||
  fail "expected at least 5 --connect= lines (local, other machine, Linux, cmd, PowerShell), got ${connect_count}"
if lines_with '--connect=' | grep -vF -- ' -- --connect=' >/dev/null; then
  fail "a --connect= line has no ' -- ' before it"
fi

# The same holds for every launch line, source tree or exported binary.
if printf '%s\n' "${banner}" | grep -E -- '--path game|isekai-(linux|windows)' |
  grep -vF -- ' -- ' >/dev/null; then
  fail "a launch line has no ' -- ' separator"
fi

# PowerShell: a quoted path followed by arguments needs the call operator.
[ "$(count_lines '& "')" -eq 1 ] || fail "expected exactly one PowerShell '& \"' line"
ps_line="$(lines_with '& "')"
case "${ps_line}" in
  *' -- --connect=<host-ip>:7777'*) ;;
  *) fail "the PowerShell line does not connect to <host-ip>:7777 after --" ;;
esac
case "${ps_line}" in
  *'isekai-windows.exe"'*) ;;
  *) fail "the PowerShell line does not quote isekai-windows.exe" ;;
esac

# cmd: the bare binary, without the PowerShell call operator.
if ! lines_with 'isekai-windows.exe -- --connect=<host-ip>:7777' |
  grep -vF -- '& "' >/dev/null; then
  fail "missing the Windows cmd connect line"
fi

# Linux exported client.
[ "$(count_lines 'isekai-linux.x86_64 -- --connect=<host-ip>:7777')" -ge 1 ] ||
  fail "missing the Linux exported-client connect line"

# A printed line ending in `\` is a continuation the heredoc failed to join.
if printf '%s\n' "${banner}" | grep -E '\\$' >/dev/null; then
  fail "a line ends in a backslash"
fi

# Every variable expanded; nothing was escaped into the output.
case "${banner}" in
  *'$'*) fail "the banner contains a literal \$" ;;
esac

# Says once what omitting --server does.
[ "$(count_lines '--server')" -eq 1 ] || fail "expected exactly one line mentioning --server"
case "${banner}" in
  *"listen server"*) ;;
  *) fail "the banner does not say the host is a listen server" ;;
esac

echo "demo banner tests passed"
