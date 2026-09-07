#!/usr/bin/env bash
# Local-dev Postgres for the oracle.
#
# CI does not call this: the template's pytest-docker harness brings up its own
# throwaway Postgres for the integration tests (plan resolution R2). This script
# is the human-facing convenience described in the S1 ticket.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# One place for the container's coordinates, so a script that starts it and a
# script that connects to it cannot disagree about where it is.
# shellcheck source=scripts/db-url.sh
. "${REPO_ROOT}/scripts/db-url.sh"

# `docker run` returns long before Postgres accepts a connection, and every
# caller's next move is to migrate. Waiting here is cheaper than each of them
# discovering the race separately.
wait_for_postgres() {
  for _ in $(seq "${DB_READY_TRIES:-60}"); do
    if docker exec "${DB_CONTAINER_NAME}" pg_isready -U "${DB_USER}" -q; then
      return 0
    fi
    sleep 1
  done
  echo "error: ${DB_CONTAINER_NAME} did not accept connections in time" >&2
  return 1
}

if [ -n "$(docker ps --quiet --filter "name=^${DB_CONTAINER_NAME}$")" ]; then
  echo "${DB_CONTAINER_NAME} is already running"
elif [ -n "$(docker ps --all --quiet --filter "name=^${DB_CONTAINER_NAME}$")" ]; then
  echo "Starting existing ${DB_CONTAINER_NAME}"
  docker start "${DB_CONTAINER_NAME}"
else
  echo "Creating ${DB_CONTAINER_NAME} from ${DB_IMAGE}"
  docker run -d \
    -e POSTGRES_USER="${DB_USER}" \
    -e POSTGRES_PASSWORD="${DB_PASSWORD}" \
    -e POSTGRES_DB="${DB_NAME}" \
    -p "${HOST_PORT}:5432" \
    --name "${DB_CONTAINER_NAME}" \
    --label "${DB_LABEL_KEY}=${DB_LABEL_VALUE}" \
    "${DB_IMAGE}"
fi

wait_for_postgres

# Printed on every path, including the two that started nothing: the URL is the
# only useful thing this script produces, and a run that leaves the caller
# guessing at it is how `DATABASE_URL` drifted onto another project's Postgres.
# `isekai_db_url` asks docker for the published port, so this is the address of
# the container that is actually up -- not of the one this shell's `HOST_PORT`
# describes.
echo "DATABASE_URL=$(isekai_db_url)"
