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
  if [ -n "${XDG_RUNTIME_DIR:-}" ]; then
    SELKIES_BASIC_AUTH_PASSWORD_FILE="$XDG_RUNTIME_DIR/whale-girl/selkies.password"
  else
    SELKIES_BASIC_AUTH_PASSWORD_FILE="${WHALE_DATA_HOME:-$HOME/.local/share/whale-girl}/runtime/selkies.password"
  fi
  export SELKIES_BASIC_AUTH_PASSWORD_FILE
  python3 -B -c 'import os, pathlib, secrets; p = pathlib.Path(os.environ["SELKIES_BASIC_AUTH_PASSWORD_FILE"]); p.parent.mkdir(parents=True, exist_ok=True, mode=0o700); fd = os.open(p, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600); os.fchmod(fd, 0o600); os.write(fd, (secrets.token_hex(32) + "\n").encode()); os.close(fd)'
fi

if [ -n "${SELKIES_BASIC_AUTH_PASSWORD_FILE:-}" ] && [ -z "${SELKIES_BASIC_AUTH_PASSWORD:-${PASSWORD:-}}" ]; then
  # 基础镜像的默认 PASSWD 会覆盖密码文件，必须让生成凭据生效。
  unset PASSWD
fi
export SELKIES_ENABLE_BASIC_AUTH=true
export SELKIES_BASIC_AUTH_USER="${SELKIES_BASIC_AUTH_USER:-whale}"
# Openbox and Xvfb remain owned by the runtime supervisor.
exec selkies --addr=127.0.0.1 --subfolder=console/desktop \
  --port="${WHALE_STREAM_PORT:-3001}" \
  --enable-basic-auth=true --enable-https=false \
  --https-port=0 --wayland=false --pelorus=false \
  --wm=false --desktop=false --enable-resize=false \
  --mode=websockets --enable-dual-mode=false
