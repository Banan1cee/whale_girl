#!/bin/sh
set -eu

if [ "$(id -u)" -ne 0 ]; then
  echo "Run this installer as root." >&2
  exit 1
fi

SOURCE_ROOT=${WHALE_SOURCE_ROOT:-$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd)}
INSTALL_ROOT=${WHALE_INSTALL_ROOT:-/opt/whale-girl}
PORT=${WHALE_STREAM_PORT:-3001}

if ! command -v selkies >/dev/null 2>&1; then
  echo "Install the Selkies binary and its dependencies before enabling browser mode." >&2
  exit 1
fi

install -d -m 0755 /etc/whale-girl
install -d -m 0755 "$INSTALL_ROOT/installer/linux/selkies"
install -m 0755 "$SOURCE_ROOT/installer/linux/selkies/start.sh" \
  "$INSTALL_ROOT/installer/linux/selkies/start.sh"

# The same supervisor must own streaming to share PrivateTmp, X11 and D-Bus.
install -d -m 0755 /etc/systemd/system/whale-girl.service.d
printf '%s\n' '[Service]' \
  'Environment=WHALE_LINUX_PROFILE=server-browser' \
  'Environment=WHALE_LINUX_BROWSER_DESKTOP=1' \
  'Environment=WHALE_STREAM_MANAGER=supervisor' \
  "Environment=WHALE_STREAM_PORT=$PORT" \
  >/etc/systemd/system/whale-girl.service.d/selkies.conf
systemctl daemon-reload
echo "Configured Supervisor browser mode. Set SELKIES_BASIC_AUTH_PASSWORD_FILE in /etc/whale-girl/environment, then restart whale-girl.service."
