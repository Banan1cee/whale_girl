#!/bin/sh
set -eu
# 从原部署目录调用。只有完整包启动入口允许首次部署。
test -f compose.yaml || { echo 'Run from the existing Compose directory.' >&2; exit 1; }
override=compose.override.yaml
if [ -e compose.override.yml ] || [ -e docker-compose.override.yml ] ||
   { [ -e "$override" ] && [ "$(head -n 1 "$override")" != '# whale-managed-image' ]; }; then
  echo 'Custom Compose override detected. Keep it and upgrade manually.' >&2; exit 1
fi
profile=$(docker compose config | sed -n 's/^ *WHALE_LINUX_PROFILE: *server-\([a-z]*\) *$/\1/p')
case "$profile" in
  browser) image='@BROWSER@' ;;
  headless) image='@HEADLESS@' ;;
  *) echo 'Unknown Whale deployment.' >&2; exit 1 ;;
esac
old=$(docker compose ps -aq whale-girl)
if [ -z "$old" ] && [ "${1:-}" != --init ]; then
  echo 'No prior deployment. Use the full package.' >&2; exit 1
fi
if [ "${1:-}" = --init ] && [ -f "$override" ]; then
  saved=$(sed -n 's/^    image: //p' "$override")
  case "$saved" in
    ghcr.io/whalegirl12/whale_girl:"$profile"-*@sha256:*) image=$saved ;;
  esac
fi
case "$image" in *@sha256:*) ;; *) echo 'Candidate has no published image digest.' >&2; exit 1 ;; esac
tmp=$(mktemp ./whale-image.XXXXXX)
trap 'rm -f "$tmp"' EXIT
write_image() { printf '# whale-managed-image\nservices:\n  whale-girl:\n    image: %s\n' "$1" >"$tmp"; }
compose() { docker compose -f compose.yaml -f "$tmp" "$@"; }
write_image "$image"
compose pull whale-girl
docker image inspect "$image" >/dev/null
if [ -n "$old" ]; then
  previous=$(docker inspect --format '{{.Image}}' "$old")
  rollback="whale-girl:rollback-${old}"
  docker image tag "$previous" "$rollback"
fi
if compose up -d --no-build --pull never --wait --wait-timeout 240 whale-girl; then
  mv "$tmp" "$override"
else
  if [ -n "$old" ]; then
    echo 'Upgrade failed. Restoring previous image.' >&2
    write_image "$rollback"
    compose up -d --no-build --pull never --wait --wait-timeout 240 whale-girl
  fi
  exit 1
fi
