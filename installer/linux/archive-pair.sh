#!/bin/sh
# 两个包从同一个临时目录压缩，第二次只补入 Node。
set -eu
stage=$1
out=$2
name=$3
node -e "if(process.platform!=='linux'||process.arch!=='x64'||process.version!=='v24.24.0') throw Error('Use Linux x64 Node 24.24.0')"
compress=gzip
if command -v pigz >/dev/null 2>&1; then compress=pigz; fi
archive() {
  file=$1
  tar -C "$stage" -I "$compress -9 -n" -cf "$out/$file" "$name"
  (cd "$out" && sha256sum "$file" > "$file.sha256")
}
archive "$name-slim.tar.gz"
mkdir -p "$stage/$name/runtime"
cp "$(node -p 'process.execPath')" "$stage/$name/runtime/node"
archive "$name.tar.gz"
(cd "$out" && cat whale-linux-*.tar.gz.sha256 > SHA256SUMS.txt && sha256sum -c SHA256SUMS.txt)
