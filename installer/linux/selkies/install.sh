#!/bin/sh
set -eu

if [ "$(id -u)" -ne 0 ]; then
  echo "Run this installer as root." >&2
  exit 1
fi

SOURCE_ROOT=${WHALE_SOURCE_ROOT:-$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd)}
INSTALL_ROOT=${WHALE_INSTALL_ROOT:-/opt/whale-girl}
PORT=${WHALE_STREAM_PORT:-3001}

install -d -m 0755 /etc/whale-girl
install -d -m 0755 "$INSTALL_ROOT/installer/linux/selkies"
install -m 0755 "$SOURCE_ROOT/installer/linux/selkies/start.sh" \
  "$INSTALL_ROOT/installer/linux/selkies/start.sh"

cat >/etc/systemd/system/whale-girl-selkies.service <<EOF
[Unit]
Description=Whale Girl optional Selkies browser desktop
After=network-online.target
ConditionPathExists=$INSTALL_ROOT/installer/linux/selkies/start.sh

[Service]
Type=simple
User=whale-girl
Group=whale-girl
WorkingDirectory=$INSTALL_ROOT
EnvironmentFile=-/etc/whale-girl/environment
Environment=WHALE_STREAM_PORT=$PORT
Environment=WHALE_ROOT=$INSTALL_ROOT
ExecStart=$INSTALL_ROOT/installer/linux/selkies/start.sh
Restart=on-failure
RestartSec=5s
NoNewPrivileges=yes

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
echo "Installed optional Selkies unit. Configure SELKIES_BASE_AUTH and TLS/proxy before enabling."
