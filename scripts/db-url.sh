#!/usr/bin/env bash
# Where the local-dev Postgres actually is, and whether it is ours.
#
# Source it for the connection parts and the two helpers below, or run it to
# print a URL:
#
#   scripts/db-url.sh              # the container's own `app` database
#   scripts/db-url.sh isekai_loop  # a named database on the same container
#
# Why this file exists: the oracle's own `DATABASE_URL` default is
# `localhost:5432`, and `HOST_PORT` moves the container off 5432 on any box
# that already has a Postgres there. `db-up.sh` starting a container on 5433
# while `alembic upgrade` runs against 5432 is not a broken run -- it is a run
# that writes into some other project's database. So the port, the credentials
# and the database name are written down once, here, and every script that
# starts the container or connects to it reads them from this one place.

DB_CONTAINER_NAME="${DB_CONTAINER_NAME:-isekai-oracle-postgres}"
DB_IMAGE="${DB_IMAGE:-postgres:15}"
DB_USER="${DB_USER:-app}"
DB_PASSWORD="${DB_PASSWORD:-app}"
DB_NAME="${DB_NAME:-app}"
# Overridable: a dev box often already has something on 5432. Only the host
# side moves; the container still listens on 5432.
HOST_PORT="${HOST_PORT:-5432}"

# The published port, asked of docker rather than assumed from the environment.
# A container left over from an earlier run is still on the port that run gave
# it, and `HOST_PORT` unset in this shell does not move it back to 5432.
# Falls back to `HOST_PORT` when there is no container yet (or no docker) --
# which is the case where `HOST_PORT` is the truth.
isekai_db_port() {
  local published
  if published="$(docker port "${DB_CONTAINER_NAME}" 5432/tcp 2>/dev/null)" && [ -n "${published}" ]; then
    # `docker port` prints one line per address family; either names the same
    # host port, so the first will do.
    published="${published%%$'\n'*}"
    printf '%s' "${published##*:}"
    return 0
  fi
  printf '%s' "${HOST_PORT}"
}

# 127.0.0.1, not localhost: docker publishes the port on IPv4, and a host that
# resolves localhost to ::1 first finds nothing there.
isekai_db_url() {
  printf 'postgresql+asyncpg://%s:%s@127.0.0.1:%s/%s' \
    "${DB_USER}" "${DB_PASSWORD}" "$(isekai_db_port)" "${1:-${DB_NAME}}"
}

# Refuse a database whose migration history is not this repo's.
#
# This is the guard on the failure above, and it has to run *before* the first
# `alembic upgrade`: pointed at a stranger's Postgres, alembic either fails
# with a revision it cannot resolve or -- if that database happens to be at a
# revision id we also have -- starts stamping our migrations onto someone
# else's schema. Cheap to ask, expensive to find out later.
#
# Run it from `oracle/` (alembic resolves its config from the CWD) with
# `DATABASE_URL` already exported.
isekai_require_repo_revision() {
  local versions_dir current known revision
  versions_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/oracle/alembic/versions"

  # stdout only: alembic's own INFO lines go to stderr (`alembic.ini`'s console
  # handler), and letting them through keeps the failure readable.
  if ! current="$(uv run alembic current)"; then
    cat >&2 <<EOF
error: could not read the migration history at ${DATABASE_URL:-<unset>}
       Either nothing is listening there, or that database belongs to another
       project and alembic cannot resolve the revision it is at. Check
       HOST_PORT and DATABASE_URL before running this again.
EOF
    return 1
  fi

  known="$(grep -hoE "^revision(: str)? *= *['\"][^'\"]+" "${versions_dir}"/*.py | sed -E "s/.*['\"]//")"

  # The second line of the same check. Alembic refusing to resolve the revision
  # is what actually catches a stranger's database today (the branch above), but
  # that is a behaviour of `alembic current`, not a promise it makes; this asks
  # the question the ticket asks -- is the reported revision one of ours -- of
  # the files on disk, where the answer cannot change under us.
  #
  # A database with no `alembic_version` table prints nothing, which is the
  # fresh-database case and fine.
  while read -r revision _; do
    [ -n "${revision}" ] || continue
    if ! printf '%s\n' "${known}" | grep -qxF "${revision}"; then
      cat >&2 <<EOF
error: ${DATABASE_URL:-<unset>} is at revision '${revision}', which this repo
       does not contain. That database belongs to something else. Refusing to
       migrate it -- check HOST_PORT and DATABASE_URL.
EOF
      return 1
    fi
  done <<<"${current}"
}

# Run, not sourced? Print the URL. (`BASH_SOURCE[0]` equals `$0` only when this
# file is the one being executed.)
if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  set -euo pipefail
  isekai_db_url "${1:-}"
  echo
fi
