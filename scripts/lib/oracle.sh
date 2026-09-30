#!/usr/bin/env bash
# Shared Oracle lifecycle for the live demo and the recorded loop.

ISEKAI_PROCESS_GROUP_PIDS=()
ORACLE_PID="${ORACLE_PID:-}"
ORACLE_WATCH_PID="${ORACLE_WATCH_PID:-}"
ISEKAI_FOREGROUND_PID="${ISEKAI_FOREGROUND_PID:-}"

isekai_register_process_group() {
  local pid="${1:-}"
  [ -n "${pid}" ] || return 0
  ISEKAI_PROCESS_GROUP_PIDS+=("${pid}")
}

isekai_cleanup_process_groups() {
  local pid

  for pid in "${ISEKAI_PROCESS_GROUP_PIDS[@]}"; do
    [ -n "${pid}" ] || continue
    kill -TERM -- "-${pid}" 2>/dev/null || true
  done
  for pid in "${ISEKAI_PROCESS_GROUP_PIDS[@]}"; do
    [ -n "${pid}" ] || continue
    wait "${pid}" 2>/dev/null || true
  done
  ISEKAI_PROCESS_GROUP_PIDS=()
}

isekai_run_foreground() {
  local status=0

  "$@" &
  ISEKAI_FOREGROUND_PID=$!
  if wait "${ISEKAI_FOREGROUND_PID}"; then
    status=0
  else
    status=$?
  fi
  ISEKAI_FOREGROUND_PID=""
  return "${status}"
}

isekai_oracle_cleanup() {
  if [ -n "${ORACLE_WATCH_PID}" ]; then
    kill -TERM "${ORACLE_WATCH_PID}" 2>/dev/null || true
    wait "${ORACLE_WATCH_PID}" 2>/dev/null || true
    ORACLE_WATCH_PID=""
  fi
  if [ -n "${ISEKAI_FOREGROUND_PID}" ]; then
    kill -TERM "${ISEKAI_FOREGROUND_PID}" 2>/dev/null || true
    wait "${ISEKAI_FOREGROUND_PID}" 2>/dev/null || true
    ISEKAI_FOREGROUND_PID=""
  fi
  isekai_cleanup_process_groups
}

isekai_oracle_exit_cleanup() {
  local status=$?

  isekai_oracle_cleanup
  exit "${status}"
}

isekai_oracle_install_cleanup_trap() {
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap isekai_oracle_exit_cleanup EXIT
}

isekai_oracle_wait_for_health() {
  local tries="${HEALTH_TRIES:-60}"

  for _ in $(seq "${tries}"); do
    if ! kill -0 "${ORACLE_PID}" 2>/dev/null; then
      isekai_error "Oracle process ${ORACLE_PID} exited before ${ORACLE_URL}/health became ready"
      return 1
    fi
    if curl -fsS "${ORACLE_URL}/health" >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  isekai_error "Oracle did not become healthy at ${ORACLE_URL} in ${tries} seconds"
  return 1
}

isekai_oracle_watch() {
  local oracle_pid="$1"
  local owner_pid="$2"

  while kill -0 "${oracle_pid}" 2>/dev/null; do
    sleep 1
  done
  echo "error: Oracle process ${oracle_pid} exited unexpectedly" >&2
  kill -TERM "${owner_pid}" 2>/dev/null || true
}

isekai_oracle_start() {
  local mode="$1"
  local model_base_url="${2:-}"
  local owner_pid

  case "${mode}" in
    live)
      ORACLE_DEMO_MODE=1 ORACLE_MODEL_MODE=live \
        ORACLE_MODEL_BASE_URL="${model_base_url}" \
        ORACLE_TOKEN="${ORACLE_TOKEN}" ISEKAI_WORLD_ID="${WORLD}" \
        setsid uv run uvicorn isekai_oracle.main:app \
          --host 127.0.0.1 --port "${ORACLE_PORT}" &
      ;;
    recorded)
      ORACLE_DEMO_MODE=1 ORACLE_MODEL_MODE=recorded \
        ORACLE_TOKEN="${ORACLE_TOKEN}" ISEKAI_WORLD_ID="${WORLD}" \
        setsid uv run uvicorn isekai_oracle.main:app \
          --host 127.0.0.1 --port "${ORACLE_PORT}" &
      ;;
    *)
      isekai_error "unknown Oracle mode '${mode}'"
      return 2
      ;;
  esac

  ORACLE_PID=$!
  isekai_register_process_group "${ORACLE_PID}"
  isekai_oracle_wait_for_health
  owner_pid="${BASHPID}"
  isekai_oracle_watch "${ORACLE_PID}" "${owner_pid}" &
  ORACLE_WATCH_PID=$!
}

# Any arguments after the world go to `seed_floor` unchanged: the recorded loop
# passes its own floor fixture that way, and the live demo passes none.
isekai_oracle_bootstrap() {
  local target_world="$1"
  shift
  local repo_root

  repo_root="${REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"

  cd "${repo_root}/oracle" || return 1
  uv sync --frozen
  isekai_require_repo_revision
  uv run alembic upgrade head
  ISEKAI_WORLD_ID="${target_world}" uv run python -m isekai_oracle.demo.seed_floor \
    --world "${target_world}" --floor 0 "$@"
}
