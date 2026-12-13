#!/bin/sh
set -eu

if [ "$(id -u)" -ne 0 ]; then
  echo "Run this uninstaller as root." >&2
  exit 1
fi

systemctl disable --now whale-girl.service 2>/dev/null || true
rm -f /etc/systemd/system/whale-girl.service /usr/local/bin/whale-linux
systemctl daemon-reload
echo "Service files removed. /opt/whale-girl, /etc/whale-girl, and /var/lib/whale-girl were preserved."
