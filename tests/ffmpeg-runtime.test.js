'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = (rel) => fs.readFileSync(path.join(root, rel), 'utf8');

test('FFmpeg 9.1 源码锁固定官方版本、长度、哈希和清华镜像', () => {
  const lock = JSON.parse(read('scripts/ffmpeg/source.lock.json'));
  assert.equal(lock.version, '9.1');
  assert.equal(lock.archive, 'ffmpeg-9.1.tar.xz');
  assert.equal(lock.official_url, 'https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz');
  assert.equal(lock.size, 12557532);
  assert.equal(lock.sha256, '1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433');
  assert.match(lock.mirrors[0], /^https:\/\/mirrors\.tuna\.tsinghua\.edu\.cn\//);
  assert.equal(lock.license, 'LGPL-2.1-or-later');
});

test('NOTICE 记录 FFmpeg 9.1 来源、参数并随包携带 LGPL 2.1 原文', () => {
  const notice = read('docs/NOTICE.md');
  const license = read('docs/licenses/FFmpeg-LGPL-2.1.txt');
  assert.match(notice, /FFmpeg 9\.1/);
  assert.match(notice, /1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433/);
  assert.match(notice, /--disable-gpl/);
  assert.match(notice, /FFmpeg-LGPL-2\.1\.txt/);
  assert.match(license, /GNU LESSER GENERAL PUBLIC LICENSE/);
  assert.match(license, /Version 2\.1, February 1999/);
  assert.match(license, /END OF TERMS AND CONDITIONS/);
});

test('下载器固定使用 32 路 Range，并校验每个分片与最终哈希', () => {
  const script = read('scripts/ffmpeg/fetch_source.py');
  assert.match(script, /DEFAULT_JOBS = 32/);
  assert.match(script, /Range.*bytes=/);
  assert.match(script, /status != 206/);
  assert.match(script, /Content-Range/);
  assert.match(script, /sha256\(data\)/);
});

test('运行时不再安装或回退到 imageio-ffmpeg wheel', () => {
  assert.doesNotMatch(read('bridge/requirements.txt'), /imageio-ffmpeg/i);
  const builder = read('scripts/build-runtime.ps1');
  assert.match(builder, /\[string\]\$FFmpegExe/);
  assert.doesNotMatch(builder, /imageio-ffmpeg==/);
  assert.match(builder, /runtime\\ffmpeg\\bin\\ffmpeg\.exe/);
  assert.match(builder, /Assert-FFmpegBinary/);
  assert.match(builder, /ffmpeg\s*=\s*\[ordered\]@/);
  assert.match(builder, /imageio_ffmpeg-\*\.dist-info/);

  const runtime = read('bridge/ffmpeg_runtime.py');
  assert.doesNotMatch(runtime, /from imageio_ffmpeg/);
  assert.doesNotMatch(runtime, /imageio_ffmpeg\/binaries/);
});

test('安装器在覆盖升级时清理旧 imageio 文件并校验随包 FFmpeg', () => {
  const installer = read('installer/whale.iss');
  assert.match(installer, /runtime\\python\\Lib\\site-packages\\imageio_ffmpeg"/);
  assert.match(installer, /RemoveLegacyImageioFFmpeg/);
  assert.match(installer, /imageio_ffmpeg-\*\.dist-info/);
  assert.match(installer, /Dir \+ 'ffmpeg\\bin\\ffmpeg\.exe'/);
  assert.match(installer, /GetSHA256OfFile\("\.\.\\runtime\\ffmpeg\\bin\\ffmpeg\.exe"\)/);
});

test('CI 必须传入经过 Ubuntu 构建和 Windows 真实验证的 FFmpeg 9.1', () => {
  const ffmpeg = read('.github/workflows/ffmpeg.yml');
  assert.match(ffmpeg, /fetch_source\.py --output-dir/);
  assert.match(ffmpeg, /build_windows\.sh/);
  assert.match(ffmpeg, /verify_windows_exe\.py/);
  assert.match(ffmpeg, /verify_runtime\.py/);
  assert.match(ffmpeg, /runs-on: ubuntu-24\.04/);
  assert.match(ffmpeg, /runs-on: windows-2022/);

  const installer = read('.github/workflows/installer.yml');
  assert.match(installer, /uses: \.\/\.github\/workflows\/ffmpeg\.yml/);
  assert.match(installer, /actions\/download-artifact@v4/);
  assert.match(installer, /-FFmpegExe artifacts\\ffmpeg\\ffmpeg\.exe/);
  assert.match(installer, /runtime\/ffmpeg/);
  assert.doesNotMatch(installer, /imageio_ffmpeg\.get_ffmpeg_exe/);
  assert.match(installer, /verify_runtime\.py/);

  const tests = read('.github/workflows/tests.yml');
  assert.match(tests, /uses: \.\/\.github\/workflows\/ffmpeg\.yml/);
  assert.match(tests, /needs: \[checks, ffmpeg\]/);
});
