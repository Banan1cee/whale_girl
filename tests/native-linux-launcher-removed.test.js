'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');

const ROOT = path.resolve(__dirname, '..');

test('旧的 Rust/GTK Linux 启动器和打包链路已移除', () => {
  for (const rel of [
    'linux/rust/src/main.rs',
    'linux/whale_gtk/__main__.py',
    'linux/whale-girl',
    'linux/whale-girl.desktop',
    'linux/scripts/build-package.sh',
    'installer/linux/rust',
    'installer/linux/whale-gtk',
    'installer/linux/build-deb.sh',
    '.github/workflows/linux-installer.yml',
  ]) {
    assert.equal(fs.existsSync(path.join(ROOT, rel)), false, `${rel} should be removed`);
  }
});

test('Flutter Linux 启动器工程和 Linux 桥接保留', () => {
  for (const rel of [
    'launcher_flutter/linux/CMakeLists.txt',
    'launcher_flutter/linux/runner/main.cc',
    'bridge_linux/__main__.py',
    'linux/feature-parity.json',
    'linux/bin/whale-linux',
    'installer/linux/server/install.sh',
    'installer/linux/docker/docker-compose.headless.yml',
  ]) {
    assert.equal(fs.existsSync(path.join(ROOT, rel)), true, `${rel} should be retained`);
  }
});
