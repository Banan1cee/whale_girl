#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
VERSION=$(node -p "require('$ROOT/scripts/platform-version').resolvePlatform('linux').version")
OUT=${WHALE_OUT_DIR:-$ROOT/artifacts/linux}
BUNDLE="$ROOT/launcher_flutter/build/linux/x64/release/bundle"
NAME="whale-linux-desktop-$VERSION"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

if [ ! -d "$BUNDLE" ]; then
  echo "Flutter Linux bundle is missing. Run: (cd launcher_flutter && flutter build linux --release)" >&2
  exit 1
fi
mkdir -p "$OUT" "$STAGE/$NAME"
for entry in package.json server.js src bridge bridge_linux linux config assets scripts vendor tools docs; do
  if [ -e "$ROOT/$entry" ]; then
    cp -a "$ROOT/$entry" "$STAGE/$NAME/"
  fi
done
mkdir -p "$STAGE/$NAME/launcher_flutter/build/linux/x64/release"
cp -a "$BUNDLE" "$STAGE/$NAME/launcher_flutter/build/linux/x64/release/"
mkdir -p "$STAGE/$NAME/installer"
cp -a "$ROOT/installer/linux" "$STAGE/$NAME/installer/"
node "$ROOT/scripts/platform-version.js" linux --stage "$STAGE/$NAME/package.json"
find "$STAGE/$NAME" -type d -name __pycache__ -prune -exec rm -rf {} +
tar -C "$STAGE" -czf "$OUT/$NAME-slim.tar.gz" "$NAME"
(cd "$OUT" && sha256sum "$NAME-slim.tar.gz") >"$OUT/$NAME-slim.tar.gz.sha256"
node -e "if(process.platform!=='linux'||process.arch!=='x64'||process.version!=='v24.24.0') throw Error('Use Linux x64 Node 24.24.0')"
mkdir -p "$STAGE/$NAME/runtime"
cp "$(node -p 'process.execPath')" "$STAGE/$NAME/runtime/node"
tar -C "$STAGE" -czf "$OUT/$NAME.tar.gz" "$NAME"
(cd "$OUT" && sha256sum "$NAME.tar.gz") >"$OUT/$NAME.tar.gz.sha256"
echo "$OUT/$NAME.tar.gz"
