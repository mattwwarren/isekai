#!/usr/bin/env bash
# Run a command in a network namespace that holds only `lo` (#1319).
#
#   scripts/netns-run.sh scripts/wipe-proof.sh sole_wipe
#
# A game host binds every interface, so a proof run on the machine's own network
# is reachable from the LAN while it lasts. In here there is no other interface.
# The local Postgres is a docker container published on the host, which the
# namespace cannot reach over TCP, so two relays carry that one port across on a
# unix socket; `DATABASE_URL` is the same inside as outside. `docker exec` works
# as it does outside, because the daemon's socket is a file.
#
# Needs unprivileged user namespaces, `ip`, docker, uv and python3. Not part of CI.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RELAY="${REPO_ROOT}/scripts/lib/loopback_relay.py"
# shellcheck source=scripts/db-url.sh
. "${REPO_ROOT}/scripts/db-url.sh"

RELAY_PID=""
CHILD_PID=""
SOCKET_DIR=""

cleanup() {
  local status=$? pid
  trap - EXIT
  for pid in "${CHILD_PID}" "${RELAY_PID}"; do
    [ -n "${pid}" ] || continue
    kill -TERM "${pid}" 2>/dev/null || true
    wait "${pid}" 2>/dev/null || true
  done
  if [ -n "${SOCKET_DIR}" ]; then rm -rf -- "${SOCKET_DIR}"; fi
  exit "${status}"
}

# start_relay <listen> <target> <ready file>
start_relay() {
  python3 "${RELAY}" "$1" "$2" >"$3" &
  RELAY_PID=$!
  for _ in $(seq 100); do
    if [ -s "$3" ]; then return 0; fi
    if ! kill -0 "${RELAY_PID}" 2>/dev/null; then break; fi
    sleep 0.1
  done
  isekai_error "the relay on $1 did not start"
  return 1
}

# In the background and waited for, so a signal reaches the trap at once.
run_child() {
  local status=0
  "$@" <&0 &
  CHILD_PID=$!
  wait "${CHILD_PID}" || status=$?
  CHILD_PID=""
  return "${status}"
}

if [ "$#" -eq 0 ]; then
  echo "usage: ${0##*/} <command> [argument...]" >&2
  exit 2
fi

trap 'exit 130' INT
trap 'exit 143' TERM
trap cleanup EXIT

if [ "$1" = "--inside" ]; then
  # --inside <socket dir> <port> <command...>, only ever from the call below.
  INSIDE_DIR="$2"
  DB_PORT="$3"
  shift 3
  ip link set lo up
  start_relay "tcp:127.0.0.1:${DB_PORT}" "unix:${INSIDE_DIR}/pg.sock" "${INSIDE_DIR}/inside.ready"
  unset http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY
  export UV_OFFLINE=1
  run_child "$@"
  exit
fi

"${REPO_ROOT}/scripts/db-up.sh"
DB_PORT="$(isekai_db_port)"
# The namespace has no network to fetch a package over.
uv sync --frozen --directory "${REPO_ROOT}/oracle"
# Directly under /tmp: a unix socket path is limited to about a hundred bytes.
SOCKET_DIR="$(mktemp -d /tmp/isekai-netns.XXXXXX)"
start_relay "unix:${SOCKET_DIR}/pg.sock" "tcp:127.0.0.1:${DB_PORT}" "${SOCKET_DIR}/outside.ready"
run_child unshare --user --map-root-user --net \
  "${REPO_ROOT}/scripts/netns-run.sh" --inside "${SOCKET_DIR}" "${DB_PORT}" "$@"
