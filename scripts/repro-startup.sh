#!/usr/bin/env bash
# Observe startup movement/camera behavior against the real game scene.
#
# This is intentionally game-only: pass the same --oracle/--world arguments as
# the live demo when you want the live floor, or omit them for the bundled
# offline floor. By default the driver supplies no movement input and watches
# for an unsolicited body move. Add --repro-drive to replay the old
# left/up/diagonal reproduction. A local observer gets its own port so it does
# not collide with the demo's listen server; an explicit --port=... or
# --connect=... argument uses the caller's network choice.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GODOT="${GODOT:-godot}"
REPRO_PORT="${REPRO_PORT:-7778}"
HAS_NETWORK_ARGUMENT=false
for arg in "$@"; do
  case "${arg}" in
    --port=*|--connect=*)
      HAS_NETWORK_ARGUMENT=true
      ;;
  esac
done

GAME_ARGS=()
if [ "${HAS_NETWORK_ARGUMENT}" = false ]; then
  GAME_ARGS+=("--port=${REPRO_PORT}")
fi

exec "${GODOT}" --path "${REPO_ROOT}/game" \
  res://tools/play/startup_repro_main.tscn \
  -- "${GAME_ARGS[@]}" "$@"
