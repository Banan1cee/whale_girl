#!/bin/sh
set -eu

if [ "$(id -u)" -ne 0 ]; then
  echo "Run this installer as root." >&2
  exit 1
fi

SOURCE_ROOT=${WHALE_SOURCE_ROOT:-$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd)}
SERVICE_USER=${WHALE_SERVICE_USER:-whale-girl}
SERVICE_GROUP=${WHALE_SERVICE_GROUP:-$SERVICE_USER}
INSTALL_ROOT=${WHALE_INSTALL_ROOT:-/opt/whale-girl}
CONFIG_HOME=${WHALE_CONFIG_HOME:-/etc/whale-girl}
DATA_HOME=${WHALE_DATA_HOME:-/var/lib/whale-girl}

apt-get update
apt-get install -y --no-install-recommends \
  python3 python3-cryptography python3-zstandard python3-gi python3-numpy python3-opencv gir1.2-atspi-2.0 \
  at-spi2-core gir1.2-gtk-3.0 libatk1.0-0t64 libatk-bridge2.0-0t64 libxdamage1 \
  dbus-x11 xvfb openbox x11-utils xdotool xclip ffmpeg pulseaudio fonts-noto-cjk

NODE=node
if [ -x "$SOURCE_ROOT/runtime/node" ]; then
  NODE="$SOURCE_ROOT/runtime/node"
elif [ -x "$INSTALL_ROOT/runtime/node" ]; then
  NODE="$INSTALL_ROOT/runtime/node"
fi
if ! "$NODE" -e 'process.exit(Number(process.versions.node.split(".")[0]) >= 22 ? 0 : 1)'; then
  echo 'Install Node.js >=22 or use the full archive.' >&2
  exit 1
fi

if ! getent group "$SERVICE_GROUP" >/dev/null 2>&1; then
  groupadd --system "$SERVICE_GROUP"
fi
if ! getent passwd "$SERVICE_USER" >/dev/null 2>&1; then
  useradd --system --gid "$SERVICE_GROUP" --home-dir "$DATA_HOME" \
    --shell /usr/sbin/nologin "$SERVICE_USER"
fi

install -d -m 0755 "$INSTALL_ROOT"
install -d -m 0700 -o "$SERVICE_USER" -g "$SERVICE_GROUP" "$CONFIG_HOME" "$DATA_HOME"
cp -a "$SOURCE_ROOT/." "$INSTALL_ROOT/"
chmod 0755 "$INSTALL_ROOT/linux/bin/whale-linux"
CLI_STAGE=$(mktemp)
trap 'rm -f "$CLI_STAGE"' EXIT
sed \
  -e "s|@USER@|$SERVICE_USER|g" \
  -e "s|@ROOT@|$INSTALL_ROOT|g" \
  -e "s|@CONFIG_HOME@|$CONFIG_HOME|g" \
  -e "s|@DATA_HOME@|$DATA_HOME|g" \
  "$INSTALL_ROOT/linux/bin/whale-linux-service.in" >"$CLI_STAGE"
install -m 0755 "$CLI_STAGE" /usr/local/bin/whale-linux

if [ ! -f "$CONFIG_HOME/config.json" ]; then
  WHALE_CONFIG_HOME="$CONFIG_HOME" WHALE_DATA_HOME="$DATA_HOME" \
    "$INSTALL_ROOT/linux/bin/whale-linux" init --profile server-headless --force \
    >"$CONFIG_HOME/init.json"
fi
chown -R "$SERVICE_USER:$SERVICE_GROUP" "$CONFIG_HOME"

UNIT=/etc/systemd/system/whale-girl.service
sed \
  -e "s|@USER@|$SERVICE_USER|g" \
  -e "s|@GROUP@|$SERVICE_GROUP|g" \
  -e "s|@ROOT@|$INSTALL_ROOT|g" \
  -e "s|@CONFIG_HOME@|$CONFIG_HOME|g" \
  -e "s|@DATA_HOME@|$DATA_HOME|g" \
  -e "s|@RUNTIME_HOME@|/run/whale-girl|g" \
  -e "s|@XDG_RUNTIME_DIR@|/run|g" \
  -e "s|@ENV_FILE@|$CONFIG_HOME/environment|g" \
  -e "s|@HOME@|$DATA_HOME|g" \
  -e "s|@WANTED_BY@|multi-user.target|g" \
  "$INSTALL_ROOT/linux/systemd/whale-girl.service.in" >"$UNIT"
chmod 0644 "$UNIT"
systemctl daemon-reload

cat <<EOF
Installed Whale Girl Linux server runtime.
Service user: $SERVICE_USER
Config: $CONFIG_HOME
Data: $DATA_HOME
Next:
  1. Give $SERVICE_USER read access to the supported WeChat account data.
  2. Add the official WeChat deb SHA-256 to $CONFIG_HOME/environment when using an image.
  3. Run: sudo whale-linux doctor
  4. Run: systemctl enable --now whale-girl.service
EOF
