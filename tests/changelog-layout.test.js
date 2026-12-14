'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const { collectEntries } = require('../scripts/changelog');

const root = path.resolve(__dirname, '..');
const read = (file) => fs.readFileSync(path.join(root, file), 'utf8');

test('主线版本按 4.4 Flutter 与 4.5 表情包拆分，当前最新为 4.5.2', () => {
  const pkg = JSON.parse(read('package.json'));
  assert.equal(pkg.version, '4.5.2');
  assert.match(read('launcher_flutter/pubspec.yaml'), /^version: 4\.5\.2$/m);

  const entries = collectEntries(root);
  assert.equal(entries[0].raw, '4.5.2');
  assert.deepEqual(
    entries.filter((entry) => entry.raw.startsWith('4.4.')).map((entry) => entry.raw),
    ['4.4.5', '4.4.4', '4.4.3', '4.4.2', '4.4.1', '4.4.0'],
  );
  assert.deepEqual(
    entries.filter((entry) => entry.raw.startsWith('4.5.')).map((entry) => entry.raw),
    ['4.5.2', '4.5.1', '4.5.0'],
  );
  assert.doesNotMatch(read('docs/CHANGELOG.md'), /^## 4\.6\.0$/m);
});

test('Linux 与 Docker 使用独立 changelog，不与 4.5.2 混写', () => {
  const linux = read('docs/linux/CHANGELOG.md');
  const docker = read('docs/docker/CHANGELOG.md');
  assert.match(linux, /独立版本线/);
  assert.match(docker, /独立版本线/);
  assert.match(linux, /^## 未发布$/m);
  assert.match(docker, /^## 未发布$/m);
  assert.doesNotMatch(linux, /4\.5\.2/);
  assert.doesNotMatch(docker, /4\.5\.2/);
  assert.match(read('docs/CHANGELOG.md'), /\[Linux\]\(linux\/CHANGELOG\.md\)/);
  assert.match(read('docs/CHANGELOG.md'), /\[Docker\]\(docker\/CHANGELOG\.md\)/);
});
