'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const root = path.resolve(__dirname, '..');

test('图标接好了：Flutter 启动器与安装包图标', () => {
  const iss = fs.readFileSync(path.join(root, 'installer/whale.iss'), 'utf8');
  const flutterIco = path.join(root, 'launcher_flutter', 'windows', 'runner', 'resources', 'app_icon.ico');
  assert.ok(fs.existsSync(flutterIco), '缺少 launcher_flutter/windows/runner/resources/app_icon.ico');
  const flutterHead = fs.readFileSync(flutterIco).subarray(0, 4);
  assert.deepEqual([...flutterHead], [0x00, 0x00, 0x01, 0x00], 'Flutter app_icon.ico 不是 ICO 文件');
  assert.match(
    iss,
    /SetupIconFile=\{#SrcDir\}\\launcher_flutter\\windows\\runner\\resources\\app_icon\.ico/,
    '安装包没有使用 Flutter 启动器图标',
  );
});
