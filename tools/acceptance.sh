#!/usr/bin/env bash
# Resident acceptance wrapper (0.2.2): keeps the client alive in
# --acceptance mode and restarts it on crash with identical args,
# so the scene + freeze frame are restored deterministically.
# After a restart, touch the command file to replay a batch.
#
# Usage: tools/acceptance.sh <cmdfile> [extra client args...]
#   e.g. tools/acceptance.sh /tmp/accept.cmd --res 1920x1080
# Then write commands into <cmdfile> (set/time/weather/camera/shot/
# quit); <cmdfile>.ready marks the freeze, <cmdfile>.done each batch.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CMD="${1:?usage: acceptance.sh <cmdfile> [client args...]}"; shift
MAX_RESTARTS="${ACCEPT_MAX_RESTARTS:-10}"
restarts=0
while true; do
  echo "[accept-wrapper] starting client (restart $restarts)"
  if command -v xvfb-run >/dev/null 2>&1 && [ -z "${DISPLAY:-}" ]; then
    xvfb-run -a "$ROOT/build/client" --acceptance "$CMD" "$@"
  else
    "$ROOT/build/client" --acceptance "$CMD" "$@"
  fi
  code=$?
  if [ "$code" -eq 0 ]; then
    echo "[accept-wrapper] client exited cleanly"
    exit 0
  fi
  restarts=$((restarts + 1))
  if [ "$restarts" -gt "$MAX_RESTARTS" ]; then
    echo "[accept-wrapper] crash limit reached ($MAX_RESTARTS), giving up" >&2
    exit "$code"
  fi
  echo "[accept-wrapper] client crashed (exit $code), restarting; touch $CMD to replay" >&2
  sleep 1
done
