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
docker() {
  case "${1:-}" in
    port)
      printf '0.0.0.0:%s\n' "${fake_docker_port}"
      ;;
    inspect) return 1 ;;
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

echo "database guard tests passed"
