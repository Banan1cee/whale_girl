#!/bin/sh
set -eu

if [ -z "${DISPLAY:-}" ]; then
  echo "Selkies must attach to the Supervisor Xvfb DISPLAY." >&2
  exit 1
fi
if ! command -v selkies-gstreamer >/dev/null 2>&1; then
  echo "Selkies is not installed. This optional component is unavailable." >&2
  exit 1
fi
if [ -z "${SELKIES_BASIC_AUTH_PASSWORD:-${PASSWORD:-}}" ] &&
   [ -z "${SELKIES_BASIC_AUTH_PASSWORD_FILE:-}" ]; then
  echo "Set SELKIES_BASIC_AUTH_PASSWORD or SELKIES_BASIC_AUTH_PASSWORD_FILE." >&2
  exit 1
fi

export SELKIES_ENABLE_BASIC_AUTH=true
exec selkies-gstreamer \
  --port "${WHALE_STREAM_PORT:-3001}" \
  --addr 0.0.0.0 \
  --enable_basic_auth true
