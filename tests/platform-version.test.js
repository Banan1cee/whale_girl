'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { resolvePlatform } = require('../scripts/platform-version');

function fixture() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-platform-version-'));
  fs.writeFileSync(path.join(root, 'package.json'), JSON.stringify({ version: '4.2.2' }));
  return root;
}

test('Windows 平台读取根目录 package.json', () => {
  const root = fixture();
  assert.equal(resolvePlatform('windows', {}, root).version, '4.2.2');
});

test('平台 tag 必须使用对应前缀且版本一致', () => {
  const root = fixture();
  assert.equal(resolvePlatform('windows', { tag: 'windows-v4.2.2' }, root).version, '4.2.2');
  assert.throws(() => resolvePlatform('windows', { tag: 'macos-v4.2.2' }, root), /windows-v/);
  assert.throws(() => resolvePlatform('linux', {}, root), /未知平台/);
});
