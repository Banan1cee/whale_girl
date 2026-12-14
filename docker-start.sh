#!/bin/sh
set -eu
cd "$(dirname "$0")"

if ! docker compose version >/dev/null 2>&1; then
  echo '请先安装 Docker 和 Docker Compose 插件（docker compose）。' >&2
  exit 1
fi
if [ "$(docker info --format '{{.OSType}}')" != linux ]; then
  echo '请启动 Docker，切换到 Linux 容器并确认当前用户有 Docker 权限。' >&2
  exit 1
fi

echo '首次构建需要下载系统依赖和微信，完成后将等待控制台就绪。'
if ! docker compose up -d --build --wait --wait-timeout 240; then
  echo '启动失败。请检查上方报错、端口和网络，运行 docker compose logs --tail 60 查看日志。' >&2
  exit 1
fi
address=$(docker compose port whale-girl 8788)
printf '控制台已就绪，请打开 http://%s/\n' "$address"
echo '复制 pairingKey 的值。重新生成会使旧密钥失效，请勿分享。'
if [ -t 0 ] && [ -t 1 ]; then
  printf '现在生成配对密钥吗？[y/N] '
  read -r answer || answer=''
  case "$answer" in
    y|Y) exec docker compose exec -T whale-girl whale-linux pairing ;;
  esac
fi
echo '获取新配对密钥：docker compose exec whale-girl whale-linux pairing'
