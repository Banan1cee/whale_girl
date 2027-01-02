#!/bin/sh
set -eu
umask 077

# 安装包把本脚本放在根目录，源码构建与归档使用同一入口。
script=$(readlink -f -- "$0")
root=$(dirname -- "$script")
case "$script" in
  */installer/linux/launch-desktop.sh) root="$root/../.." ;;
esac
cd "$root"
launcher=./launcher_flutter/build/linux/x64/release/bundle/whale_launcher
if [ ! -x "$launcher" ] || [ ! -x ./linux/bin/whale-linux ]; then
  echo '找不到可执行的 Linux 启动器或后台脚本，请完整解压桌面包并保留执行权限。' >&2
  exit 1
fi
if [ ! -x /usr/bin/python3 ]; then
  echo '请先安装系统 Python 3。Ubuntu 可执行 sudo apt install python3' >&2
  exit 1
fi

# Flutter 运行时才加载 OpenGL ES，单独检查 ldd 会漏掉它，缺失时引擎直接中止。
/usr/bin/python3 -I -B - <<'PY'
import ctypes
import sys

packages = {
    'libgtk-3.so.0': 'libgtk-3-0t64',
    'libayatana-appindicator3.so.1': 'libayatana-appindicator3-1',
    'libEGL.so.1': 'libegl1',
    'libGLESv2.so.2': 'libgles2',
}
missing = []
for library, package in packages.items():
    try:
        ctypes.CDLL(library)
    except OSError:
        missing.append(package)
if missing:
    print('缺少桌面运行库。Ubuntu 24.04 可执行 sudo apt install ' + ' '.join(missing), file=sys.stderr)
    sys.exit(1)
PY

node=node
if [ -f ./runtime/node ]; then node=./runtime/node; fi
if ! version=$("$node" ./src/infra/nodeRuntime.js 2>/dev/null); then
  echo "需要 Node.js 24.24.0 或更高版本，当前为 ${version:-不可用}。请使用完整包或升级系统 Node.js。" >&2
  exit 1
fi
if [ "${1:-}" = --check ]; then
  echo "Linux 桌面基础运行库检查通过 · Node.js $version"
  exit 0
fi
# --check 只做静态检查。真正打开新目录时才尝试释放旧目录的空闲后台。
if ! ./linux/bin/whale-linux desktop-prepare >/dev/null; then
  echo '无法确认或切换桌面后台。请检查当前用户的配置和控制会话。若旧版仍在运行，请先在原目录停止内核并退出后台，再启动此版本。' >&2
  exit 1
fi
exec "$launcher" "$@"
