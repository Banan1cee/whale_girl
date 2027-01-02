#!/usr/bin/env bash
# 在独立 Xvfb 与 D-Bus 会话中检查 Release 窗口，避免触碰开发机的用户数据。
set -euo pipefail
cd "$(dirname "$0")/../.."
temp=$(mktemp -d)
export WHALE_DATA_HOME="$temp/data" WHALE_CONFIG_HOME="$temp/config"
export XDG_RUNTIME_DIR="$temp/run" LIBGL_ALWAYS_SOFTWARE=1 LANG=C.UTF-8
mkdir -m 700 "$XDG_RUNTIME_DIR"
cleanup() {
  for child in "${app:-}" "${wm:-}"; do
    if [[ -n "$child" ]]; then
      kill "$child" 2>/dev/null || true
      wait "$child" 2>/dev/null || true
    fi
  done
  rm -rf -- "$temp"
}
trap cleanup EXIT
openbox >"$temp/openbox.log" 2>&1 &
wm=$!
sh installer/linux/launch-desktop.sh &
app=$!
for ((i = 0; i < 120; ++i)); do
  if ! kill -0 "$app" 2>/dev/null; then
    echo '启动器提前退出' >&2
    exit 1
  fi
  if xdotool search --all --onlyvisible --pid "$app" --name '^鲸鲸$' >/dev/null; then
    # 等过初始化，避免窗口一闪即退也被当作成功。
    sleep 3
    kill -0 "$app"
    xdotool search --all --onlyvisible --pid "$app" --name '^鲸鲸$' >/dev/null
    echo '启动器窗口已显示'
    exit 0
  fi
  sleep 0.25
done
echo '未找到启动器窗口' >&2
exit 1
