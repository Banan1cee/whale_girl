#!/bin/sh
set -eu

if [ -z "${DISPLAY:-}" ]; then
  echo "Selkies must attach to the Supervisor Xvfb DISPLAY." >&2
  exit 1
fi
if ! command -v selkies >/dev/null 2>&1; then
  echo "Selkies is not installed. This optional component is unavailable." >&2
  exit 1
fi
if [ -z "${SELKIES_BASIC_AUTH_PASSWORD:-${PASSWORD:-}}" ] &&
   [ -z "${SELKIES_BASIC_AUTH_PASSWORD_FILE:-}" ]; then
  echo "Set SELKIES_BASIC_AUTH_PASSWORD or SELKIES_BASIC_AUTH_PASSWORD_FILE." >&2
  exit 1
fi

export SELKIES_ENABLE_BASIC_AUTH=true
export SELKIES_BASIC_AUTH_USER="${SELKIES_BASIC_AUTH_USER:-whale}"
# Openbox and Xvfb remain owned by the runtime supervisor.
exec selkies --public \
  --port="${WHALE_STREAM_PORT:-3001}" \
  --enable-basic-auth=true --enable-https=false \
  --https-port=0 --wayland=false --pelorus=false \
  --wm=false --desktop=false --enable-resize=false \
  --mode=websockets --enable-dual-mode=false
