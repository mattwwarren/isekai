#!/usr/bin/env bash
# Focused tests for the database guard's fail-closed paths.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/db-url.sh
. "${REPO_ROOT}/scripts/db-url.sh"

# No real Docker is needed here. This models the exact state that used to pass:
# a valid-looking URL, no container under DB_CONTAINER_NAME, and no explicit
# CI service-container declaration.
fake_docker_port=5432
# Every `docker exec` is appended to this file, one line per call. A file, not a
# bash array: the callers capture output in a subshell, so an array append would
# never reach this shell and every "no calls" check would pass vacuously.
docker_call_log="$(mktemp)"
trap 'rm -f "${docker_call_log}"' EXIT
fake_label=""
fake_drop_rc=0
docker() {
  case "${1:-}" in
    port)
      printf '0.0.0.0:%s\n' "${fake_docker_port}"
      ;;
    inspect)
      case "$*" in
        *--format*) printf '%s' "${fake_label}" ;;
        *) [ -n "${fake_label}" ] ;;
      esac
      ;;
    exec)
      printf '%s\n' "$*" >> "${docker_call_log}"
      case "$*" in
        *" dropdb "*) return "${fake_drop_rc}" ;;
      esac
      ;;
    *)
      printf 'unexpected docker operation: %s\n' "${1:-<none>}" >&2
      return 1
      ;;
  esac
}

DATABASE_URL="postgresql+asyncpg://app:app@127.0.0.1:5432/app"
HOST_PORT=5432
SKIP_DB_UP=0
CI=
if output="$(isekai_require_fresh_target 2>&1)"; then
  printf 'expected the no-container guard to refuse a fresh target\n' >&2
  exit 1
fi
case "${output}" in
  *"no container named"*) ;;
  *)
    printf 'unexpected no-container refusal:\n%s\n' "${output}" >&2
    exit 1
    ;;
esac

SKIP_DB_UP=1
CI=
if output="$(isekai_require_fresh_target 2>&1)"; then
  printf 'expected SKIP_DB_UP outside CI to be refused\n' >&2
  exit 1
fi
case "${output}" in
  *"only supported in CI"*) ;;
  *)
    printf 'unexpected non-CI refusal:\n%s\n' "${output}" >&2
    exit 1
    ;;
esac

CI=true
isekai_require_fresh_target

fake_docker_port=5433
if isekai_require_fresh_target 2>/dev/null; then
  printf 'expected a URL port that disagrees with Docker to be refused\n' >&2
  exit 1
fi

DATABASE_URL="postgresql+asyncpg://app:app@localhost:5432/app"
if isekai_require_fresh_target 2>/dev/null; then
  printf 'expected a non-loopback host to be refused\n' >&2
  exit 1
fi

calls() { wc -l < "${docker_call_log}" | tr -d ' '; }
reset_log() { : > "${docker_call_log}"; }
fail() { printf '%s\n' "$*" >&2; exit 1; }

# Reset refusals: non-zero, an error line, and zero docker exec calls.
expect_reset_refused() {
  reset_log
  if output="$(isekai_reset_database "$1" 2>&1)"; then
    fail "expected reset of '$1' to be refused"
  fi
  case "${output}" in *"error:"*) ;; *) fail "no error line for '$1': ${output}" ;; esac
  [ "$(calls)" -eq 0 ] || fail "refused reset of '$1' still made $(calls) docker exec call(s)"
}

expect_name_refused() {
  if output="$(isekai_require_resettable_database "$1" 2>&1)"; then
    fail "expected resettable-name guard to refuse '$1'"
  fi
  case "${output}" in *"error:"*) ;; *) fail "no error line for name '$1'" ;; esac
}

expect_name_accepted() {
  isekai_require_resettable_database "$1" || fail "expected resettable-name guard to accept '$1'"
}

DATABASE_URL="postgresql+asyncpg://app:app@127.0.0.1:5432/app"
SKIP_DB_UP=0
CI=
fake_label="${DB_LABEL_VALUE}"

for name in "" app postgres template0 template1 foo isekai_world isekai_oracle \
  isekai_loopx isekai_loop_ isekai_x\;drop "isekai x" 'isekai_"x' ISEKAI_LOOP \
  isekai_loop-dev; do
  expect_name_refused "${name}"
  expect_reset_refused "${name}"
done

# The guard compares against the live DB_NAME, not a copy of it.
saved_db_name="${DB_NAME}"
DB_NAME=isekai_foo
expect_name_refused isekai_foo
expect_reset_refused isekai_foo
DB_NAME="${saved_db_name}"

for name in isekai_loop isekai_loop_dev1122 isekai_loop_946; do
  expect_name_accepted "${name}"
done

# CI's declared path must never reset, whatever the caller does.
SKIP_DB_UP=1
CI=true
expect_reset_refused isekai_loop
SKIP_DB_UP=0
CI=

# Container identity is proven before the drop: no label, no reset.
fake_label=""
expect_reset_refused isekai_loop_t
fake_label="${DB_LABEL_VALUE}"

# The reset sequence: exactly one drop, then one create, in that order.
reset_log
isekai_reset_database isekai_loop_t >/dev/null
expected_calls="exec ${DB_CONTAINER_NAME} dropdb -U ${DB_USER} --if-exists isekai_loop_t
exec ${DB_CONTAINER_NAME} createdb -U ${DB_USER} isekai_loop_t"
[ "$(cat "${docker_call_log}")" = "${expected_calls}" ] \
  || fail "unexpected reset sequence: $(cat "${docker_call_log}")"

# A drop that fails (a session still attached) stops before the create.
reset_log
fake_drop_rc=1
if output="$(isekai_reset_database isekai_loop_t 2>&1)"; then
  fail "expected a failed drop to fail the reset"
fi
fake_drop_rc=0
case "${output}" in *"in use"*"LOOP_DB_NAME"*) ;; *) fail "drop failure message unhelpful: ${output}" ;; esac
[ "$(calls)" -eq 1 ] || fail "failed drop still ran createdb: $(cat "${docker_call_log}")"

# The revision check. `uv` is stubbed inside a subshell so the stub cannot leak
# into other cases; $1 is what `alembic current` prints.
check_revision() (
  current_line="$1"
  uv() {
    case "$*" in
      "run alembic current") printf '%s\n' "${current_line}" ;;
      "run python -c "*) printf 'rev_a\nrev_b\n' ;;
      "run alembic heads") printf 'rev_b (head)\n' ;;
      *) printf 'unexpected uv operation: %s\n' "$*" >&2; return 1 ;;
    esac
  }
  SKIP_DB_UP=0
  CI=
  isekai_require_repo_revision
)

for line in "rev_b (head)" "rev_a"; do
  output="$(check_revision "${line}" 2>&1)" \
    || fail "expected revision '${line}' to be accepted: ${output}"
done

# `rev_` is a substring of a known id, so only a whole-line match refuses it.
for line in rev_zzz rev_; do
  if output="$(check_revision "${line}" 2>&1)"; then
    fail "expected revision '${line}' to be refused"
  fi
  case "${output}" in
    *"which this repo does not contain"*) ;;
    *) fail "unexpected refusal for revision '${line}': ${output}" ;;
  esac
done

echo "database guard tests passed"
