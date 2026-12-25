'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');

const root = path.resolve(__dirname, '..');
const read = (file) => fs.readFileSync(path.join(root, file), 'utf8');
const versionHeadings = (text) => [...text.matchAll(/^##\s+(\d+\.\d+(?:\.\d+){0,2})\s*$/gm)]
  .map((match) => match[1]);

test('Windows 主线版本、启动器和更新记录一致，保留完整的旧版更新记录', () => {
  const pkg = JSON.parse(read('package.json'));
  const launcher = read('launcher_flutter/pubspec.yaml').match(/^version:\s*(\S+)$/m);
  const dartVersion = pkg.version.replace(/^(\d+\.\d+\.\d+)\.(\d+)$/, '$1+$2');
  assert.equal(launcher?.[1], dartVersion);

  const headings = versionHeadings(read('docs/CHANGELOG.md'));
  assert.equal(headings[0], pkg.version);
  const start = headings.indexOf('4.6.2');
  assert.notEqual(start, -1);
  assert.deepEqual(headings.slice(start, start + 12), [
    '4.6.2', '4.6.1', '4.6.0', '4.5.2', '4.5.1', '4.5.0',
    '4.4.5', '4.4.4', '4.4.3', '4.4.2', '4.4.1', '4.4.0',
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
