#!/usr/bin/env bash
# Local-dev Postgres for the oracle.
#
# CI does not call this: the template's pytest-docker harness brings up its own
# throwaway Postgres for the integration tests (plan resolution R2). This script
# is the human-facing convenience described in the S1 ticket.
set -euo pipefail

CONTAINER_NAME="isekai-oracle-postgres"
IMAGE="postgres:15"
# Overridable: a dev box often already has something on 5432. Only the host side
# moves; the container still listens on 5432.
HOST_PORT="${HOST_PORT:-5432}"

if [ -n "$(docker ps --quiet --filter "name=^${CONTAINER_NAME}$")" ]; then
  echo "${CONTAINER_NAME} is already running"
  exit 0
fi

if [ -n "$(docker ps --all --quiet --filter "name=^${CONTAINER_NAME}$")" ]; then
  echo "Starting existing ${CONTAINER_NAME}"
  docker start "${CONTAINER_NAME}"
  exit 0
fi

echo "Creating ${CONTAINER_NAME} from ${IMAGE}"
docker run -d \
  -e POSTGRES_USER=app \
  -e POSTGRES_PASSWORD=app \
  -e POSTGRES_DB=app \
  -p "${HOST_PORT}:5432" \
  --name "${CONTAINER_NAME}" \
  "${IMAGE}"
