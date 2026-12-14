#!/bin/sh
set -eu

ROOT=${WHALE_ROOT:-$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd)}
DATA_HOME=${WHALE_DATA_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}/whale-girl}
CONFIG_HOME=${WHALE_CONFIG_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/whale-girl}
UNIT_HOME=${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user
ENV_FILE=${WHALE_ENV_FILE:-$CONFIG_HOME/environment}
DISPLAY_VALUE=${DISPLAY:?DISPLAY is required}
XAUTHORITY_VALUE=${XAUTHORITY:-$HOME/.Xauthority}

mkdir -p "$DATA_HOME" "$CONFIG_HOME" "$UNIT_HOME"
chmod 0700 "$DATA_HOME" "$CONFIG_HOME"
if [ ! -f "$CONFIG_HOME/config.json" ]; then
  WHALE_ROOT="$ROOT" WHALE_DATA_HOME="$DATA_HOME" WHALE_CONFIG_HOME="$CONFIG_HOME" \
    "$ROOT/linux/bin/whale-linux" init --profile desktop --force >/dev/null
fi

sed \
  -e "s|@ROOT@|$ROOT|g" \
  -e "s|@DATA_HOME@|$DATA_HOME|g" \
  -e "s|@CONFIG_HOME@|$CONFIG_HOME|g" \
  -e "s|@ENV_FILE@|$ENV_FILE|g" \
  -e "s|@DISPLAY@|$DISPLAY_VALUE|g" \
  -e "s|@XAUTHORITY@|$XAUTHORITY_VALUE|g" \
  "$ROOT/linux/systemd/whale-girl-user.service.in" \
  >"$UNIT_HOME/whale-girl.service"

systemctl --user daemon-reload
systemctl --user enable whale-girl.service
echo "Installed user service: $UNIT_HOME/whale-girl.service"
