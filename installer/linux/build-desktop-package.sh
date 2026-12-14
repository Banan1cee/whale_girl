#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
VERSION=${WHALE_VERSION:-$(node -p "require('$ROOT/package.json').version")}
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
for entry in package.json server.js src bridge bridge_linux linux installer config assets scripts vendor tools docs; do
  if [ -e "$ROOT/$entry" ]; then
    cp -a "$ROOT/$entry" "$STAGE/$NAME/"
  fi
done
mkdir -p "$STAGE/$NAME/launcher_flutter/build/linux/x64/release"
cp -a "$BUNDLE" "$STAGE/$NAME/launcher_flutter/build/linux/x64/release/"
find "$STAGE/$NAME" -type d -name __pycache__ -prune -exec rm -rf {} +
tar -C "$STAGE" -czf "$OUT/$NAME.tar.gz" "$NAME"
sha256sum "$OUT/$NAME.tar.gz" >"$OUT/$NAME.tar.gz.sha256"
echo "$OUT/$NAME.tar.gz"
