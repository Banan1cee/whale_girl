'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');

const root = path.resolve(__dirname, '..');
const read = (file) => fs.readFileSync(path.join(root, file), 'utf8');
const versionHeadings = (text) => [...text.matchAll(/^##\s+(\d+\.\d+(?:\.\d+){0,2})\s*$/gm)]
  .map((match) => match[1]);

test('Windows 主线更新记录保持单份，最新版本与 package.json 一致', () => {
  const pkg = JSON.parse(read('package.json'));
  assert.match(read('launcher_flutter/pubspec.yaml'), /^version: 4\.6\.0$/m);

  const headings = versionHeadings(read('docs/CHANGELOG.md'));
  assert.equal(headings[0], pkg.version);
  assert.deepEqual(headings.slice(1, 11), [
    '4.6.1', '4.6.0', '4.5.2', '4.5.1', '4.5.0',
    '4.4.5', '4.4.4', '4.4.3', '4.4.2', '4.4.1',
  ]);
  assert.equal(headings.filter(version => version === pkg.version).length, 1);
  assert.equal(fs.existsSync(path.join(root, 'docs/4.4/CHANGELOG.md')), false);
  assert.equal(fs.existsSync(path.join(root, 'docs/4.5/CHANGELOG.md')), false);
});

test('Linux 与 Docker 使用独立 changelog，不与 Windows 主线混写', () => {
  const linux = read('docs/linux/CHANGELOG.md');
  const docker = read('docs/docker/CHANGELOG.md');
  assert.match(linux, /独立版本线/);
  assert.match(docker, /独立版本线/);
  assert.match(linux, /^## 未发布$/m);
  assert.match(docker, /^## 未发布$/m);
  assert.doesNotMatch(linux, /4\.6\.0/);
  assert.doesNotMatch(docker, /4\.6\.0/);
});
