'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.resolve(__dirname, '..');
const ASSETS = path.join(ROOT, 'assets', 'stickers');
function readJson(file) {
  return JSON.parse(fs.readFileSync(file, 'utf8'));
}

function sha256(file) {
  return crypto.createHash('sha256').update(fs.readFileSync(file)).digest('hex');
}

test('官方表情语义库覆盖清单中全部 43 张图片且哈希真实匹配', () => {
  const manifest = readJson(path.join(ASSETS, 'manifest.json'));
  const descriptions = readJson(path.join(ROOT, 'src', 'adapters', 'stickerDescriptions.json'));

  assert.equal(manifest.version, 1);
  assert.ok(!manifest.files.some(item => item.sha256.startsWith('14c851985d3fe239')));
  assert.equal(manifest.files.length, 43);
  assert.equal(Object.keys(descriptions).length, 43);
  assert.equal(new Set(manifest.files.map(item => item.file)).size, 43);

  for (const item of manifest.files) {
    const file = path.join(ASSETS, item.file);
    assert.equal(sha256(file), item.sha256, item.file + ' 的清单哈希不一致');
    assert.ok(descriptions[item.sha256], item.file + ' 缺少按内容哈希建立的语义描述');
  }

});

test('四分类数量和随包资源目录一致', () => {
  const manifest = readJson(path.join(ASSETS, 'manifest.json'));
  const counts = {};
  for (const item of manifest.files) {
    const category = item.file.split('/')[0];
    counts[category] = (counts[category] || 0) + 1;
  }
  assert.deepEqual(counts, {
    傲娇: 9,
    大肥鱼: 16,
    开心: 9,
    炸毛: 9,
  });

  const directories = fs.readdirSync(ASSETS, { withFileTypes: true })
    .filter(entry => entry.isDirectory())
    .map(entry => entry.name)
    .sort();
  assert.deepEqual(directories, Object.keys(counts).sort());
});
