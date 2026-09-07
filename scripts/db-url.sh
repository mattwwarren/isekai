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
# Stamped onto the container `db-up.sh` creates, and checked back by
# `isekai_require_fresh_target`. A container name and a published port are
# both things a completely unrelated container can satisfy by coincidence
# (same name reused, same port free at the same moment) -- this label is not,
# because nothing but this repo's own `db-up.sh` ever sets it.
DB_LABEL_KEY="${DB_LABEL_KEY:-dev.isekai.db-owner}"
DB_LABEL_VALUE="${DB_LABEL_VALUE:-isekai-oracle}"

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

# Prints, to stderr, exactly what is about to happen -- so a guard that ever
# does wrongly approve a stranger's database still leaves a recoverable trail
# in the run's own output instead of silently mutating it.
isekai_announce_upgrade() {
  echo "warning: about to run 'alembic upgrade head' against ${DATABASE_URL:-<unset>}" >&2
  uv run alembic heads 2>/dev/null | sed 's/^/  target revision: /' >&2 || true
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
  # A database with no `alembic_version` table prints nothing. That is *also*
  # what a stranger's Postgres that has simply never run alembic prints -- the
  # two are indistinguishable from history alone, see `isekai_require_fresh_target`.
  local saw_revision=0
  while read -r revision _; do
    [ -n "${revision}" ] || continue
    saw_revision=1
    if ! printf '%s\n' "${known}" | grep -qxF "${revision}"; then
      cat >&2 <<EOF
error: ${DATABASE_URL:-<unset>} is at revision '${revision}', which this repo
       does not contain. That database belongs to something else. Refusing to
       migrate it -- check HOST_PORT and DATABASE_URL.
EOF
      return 1
    fi
  done <<<"${current}"

  if [ "${saw_revision}" -eq 0 ]; then
    isekai_require_fresh_target || return 1
  fi

  isekai_announce_upgrade
}

# The other half of the check above. An unstamped database (no history at all)
# is safe to auto-migrate only when it is actually one of this repo's own.
# Name, host and port are all things an unrelated database can satisfy by
# coincidence -- a container merely *named* the same thing, or a bogus host
# that happens to carry the same port number, both pass a check that stops at
# those three fields (see the ticket's two live repros). So this checks them
# as a cheap first filter, then falls back to the one thing coincidence can't
# produce: the label `db-up.sh` stamps on the container it actually creates.
isekai_require_fresh_target() {
  local url db port host host_port_db
  url="${DATABASE_URL:-}"
  host_port_db="${url#*://}"
  host_port_db="${host_port_db#*@}"
  db="${host_port_db##*/}"
  host="${host_port_db%%/*}"
  host="${host%%:*}"
  port="${host_port_db%%/*}"
  port="${port##*:}"

  case "${db}" in
    "${DB_NAME}" | "${LOOP_DB_NAME:-isekai_loop}") ;;
    *)
      cat >&2 <<EOF
error: ${url:-<unset>} has no migration history, and its database name
       '${db}' is not one this repo manages (expected '${DB_NAME}' or
       '${LOOP_DB_NAME:-isekai_loop}'). Refusing to migrate an unstamped
       database that may belong to something else -- check DATABASE_URL.
EOF
      return 1
      ;;
  esac

  # `isekai_db_url` never emits any other host -- docker publishes on IPv4, so
  # this is the one address this tooling itself could ever have produced.
  # Anything else did not come from `db-up.sh`, no matter what port or
  # database name it also happens to carry.
  if [ "${host}" != "127.0.0.1" ]; then
    cat >&2 <<EOF
error: ${url:-<unset>} has no migration history, and its host '${host}' is
       not 127.0.0.1, the only host this repo's own tooling ever connects
       through. Refusing to migrate an unstamped database that may belong to
       something else -- check DATABASE_URL.
EOF
    return 1
  fi

  if [ "${port}" != "$(isekai_db_port)" ]; then
    cat >&2 <<EOF
error: ${url:-<unset>} has no migration history, and its port (${port}) does
       not match ${DB_CONTAINER_NAME}'s published port ($(isekai_db_port)).
       Refusing to migrate an unstamped database that may belong to something
       else -- check HOST_PORT and DATABASE_URL.
EOF
    return 1
  fi

  # Name, host and port all matched -- but a container is only required to be
  # *listening* there, not to be ours. If a container by this name actually
  # exists, demand the label db-up.sh stamps on creation; anything else
  # (including a same-named container someone else started) fails closed.
  #
  # No container by that name at all is *not* automatically CI's shape --
  # that used to be assumed here, and it is exactly the coincidence-based
  # bypass this label check exists to close (see the ticket's repro: point
  # `DB_CONTAINER_NAME` at a name nothing answers to, and host+port+db-name
  # alone waved a stranger's container through). CI's actual shape already has
  # a name for itself: `loop-test.sh` sets `SKIP_DB_UP=1` precisely when the
  # database is someone else's Postgres that `db-up.sh` never touched. So that
  # is the one declared, documented opt-out permitted to skip the label --
  # anything else with no container under this name is refused, not waved
  # through.
  if docker inspect "${DB_CONTAINER_NAME}" >/dev/null 2>&1; then
    local label
    label="$(docker inspect --format "{{index .Config.Labels \"${DB_LABEL_KEY}\"}}" "${DB_CONTAINER_NAME}" 2>/dev/null)"
    if [ "${label}" != "${DB_LABEL_VALUE}" ]; then
      cat >&2 <<EOF
error: ${url:-<unset>} has no migration history, and the container named
       '${DB_CONTAINER_NAME}' is missing the '${DB_LABEL_KEY}' label
       db-up.sh stamps on the ones it creates. Refusing to migrate an
       unstamped database behind a container this repo did not create --
       recreate it with db-up.sh, or check DATABASE_URL.
EOF
      return 1
    fi
  elif [ "${SKIP_DB_UP:-0}" != "1" ]; then
    cat >&2 <<EOF
error: ${url:-<unset>} has no migration history, and no container named
       '${DB_CONTAINER_NAME}' exists to check the '${DB_LABEL_KEY}' label
       against. Refusing to migrate an unstamped database with nothing to
       prove db-up.sh ever created it -- run db-up.sh, or set SKIP_DB_UP=1
       only when DATABASE_URL is known to point at CI's own service
       container.
EOF
    return 1
  fi
}

# Run, not sourced? Print the URL. (`BASH_SOURCE[0]` equals `$0` only when this
# file is the one being executed.)
if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  set -euo pipefail
  isekai_db_url "${1:-}"
  echo
fi
