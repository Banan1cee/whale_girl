#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "usage: $0 <ffmpeg-9.1.tar.xz> <output-dir>" >&2
  exit 2
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LOCK="$ROOT/scripts/ffmpeg/source.lock.json"
VERIFY="$ROOT/scripts/ffmpeg/verify_windows_exe.py"
SOURCE_ARCHIVE="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
OUTPUT_DIR="$2"
MAKE_BIN="${MAKE_BIN:-make}"
BUILD_JOBS="${FFMPEG_BUILD_JOBS:-4}"
PREFIX="x86_64-w64-mingw32-"

mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"

EXPECTED_VERSION="$(python - "$LOCK" <<'PY'
import json, sys
print(json.load(open(sys.argv[1], encoding="utf-8"))["version"])
PY
)"

WORK="$(mktemp -d "$OUTPUT_DIR/build.XXXXXX")"
trap 'rm -rf -- "$WORK"' EXIT
mkdir -p "$WORK/src" "$WORK/out"
tar --no-same-owner --no-same-permissions -xJf "$SOURCE_ARCHIVE" -C "$WORK/src"

mapfile -t TOP_LEVEL < <(find "$WORK/src" -mindepth 1 -maxdepth 1 -type d -printf '%p\n')
if [[ ${#TOP_LEVEL[@]} -ne 1 ]]; then
  echo "unexpected source archive layout: ${#TOP_LEVEL[@]} top-level directories" >&2
  exit 1
fi
SOURCE_DIR="${TOP_LEVEL[0]}"
RELEASE="$(tr -d '\r\n' < "$SOURCE_DIR/RELEASE")"
if [[ "$RELEASE" != "$EXPECTED_VERSION" ]]; then
  echo "FFmpeg RELEASE is '$RELEASE', expected '$EXPECTED_VERSION'" >&2
  exit 1
fi

CONFIGURE_ARGS=(
  --target-os=mingw32
  --arch=x86_64
  "--cross-prefix=$PREFIX"
  --enable-static
  --disable-shared
  --disable-gpl
  --disable-version3
  --disable-nonfree
  --disable-autodetect
  --disable-x86asm
  --disable-avdevice
  --disable-doc
  --disable-debug
  --disable-ffplay
  --disable-ffprobe
  --extra-ldflags=-static
)

printf '%s\n' "${CONFIGURE_ARGS[@]}" > "$OUTPUT_DIR/configure-args.txt"

(
  cd "$SOURCE_DIR"
  ./configure "${CONFIGURE_ARGS[@]}"
  "$MAKE_BIN" -j"$BUILD_JOBS" ffmpeg.exe
  "${PREFIX}strip" --strip-all ffmpeg.exe
)

cp "$SOURCE_DIR/ffmpeg.exe" "$WORK/out/ffmpeg.exe"
python "$VERIFY" \
  --exe "$WORK/out/ffmpeg.exe" \
  --machine x64 \
  --system-dlls-only \
  --json > "$WORK/out/pe.json"

TOOLCHAIN="$("${PREFIX}gcc" --version | head -n 1)"
python - "$LOCK" "$WORK/out" "$OUTPUT_DIR" "$TOOLCHAIN" "$BUILD_JOBS" <<'PY'
import hashlib
import json
from pathlib import Path
import shutil
import sys

lock = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
work = Path(sys.argv[2])
output = Path(sys.argv[3])
toolchain = sys.argv[4]
build_jobs = int(sys.argv[5])

exe = work / "ffmpeg.exe"
pe = json.loads((work / "pe.json").read_text(encoding="utf-8"))
configure_args = [
    line for line in (output / "configure-args.txt").read_text(encoding="utf-8").splitlines()
    if line
]
record = {
    "schema": 1,
    "version": lock["version"],
    "source": {
        "archive": lock["archive"],
        "official_url": lock["official_url"],
        "size": lock["size"],
        "sha256": lock["sha256"],
        "license": lock["license"],
    },
    "configureArgs": configure_args,
    "toolchain": toolchain,
    "buildJobs": build_jobs,
    "executable": {
        "file": "ffmpeg.exe",
        "size": exe.stat().st_size,
        "sha256": hashlib.sha256(exe.read_bytes()).hexdigest(),
        "machine": pe["machine"],
        "imports": pe["imports"],
    },
}
shutil.copy2(exe, output / "ffmpeg.exe")
(output / "build-info.json").write_text(
    json.dumps(record, ensure_ascii=False, indent=2) + "\n",
    encoding="utf-8",
)
print(
    f"[ffmpeg-build] FFmpeg {record['version']} "
    f"{record['executable']['size']} bytes "
    f"sha256={record['executable']['sha256']}"
)
PY
