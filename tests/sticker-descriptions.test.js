'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.resolve(__dirname, '..');
const ASSETS = path.join(ROOT, 'assets', 'stickers');
const FIELDS = [
  'action',
  'avoidWhen',
  'emotion',
  'enabled',
  'intensity',
  'intent',
  'keywords',
  'meaning',
  'source',
  'summary',
  'tone',
  'useWhen',
  'visibleText',
].sort();
const REQUIRED_LISTS = ['emotion', 'intent', 'tone', 'action', 'useWhen', 'avoidWhen', 'keywords'];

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

  assert.equal(new Set(Object.values(descriptions).map(item => item.summary)).size, 43);
  assert.equal(new Set(Object.values(descriptions).map(item => item.meaning)).size, 43);
});

test('每条官方语义都符合统一 metadata 契约并包含可检索信息', () => {
  const descriptions = readJson(path.join(ROOT, 'src', 'adapters', 'stickerDescriptions.json'));

  for (const [hash, item] of Object.entries(descriptions)) {
    assert.match(hash, /^[a-f0-9]{64}$/);
    assert.deepEqual(Object.keys(item).sort(), FIELDS, hash + ' 的字段集合不符合契约');
    assert.equal(typeof item.summary, 'string');
    assert.equal(typeof item.meaning, 'string');
    assert.ok(item.summary.trim(), hash + ' 缺少 summary');
    assert.ok(item.meaning.trim(), hash + ' 缺少 meaning');
    assert.notEqual(item.summary, item.meaning, hash + ' 的 summary 与 meaning 不应重复');
    assert.ok(Number.isInteger(item.intensity));
    assert.ok(item.intensity >= 1 && item.intensity <= 5, hash + ' 的 intensity 越界');
    assert.equal(item.enabled, true);
    assert.equal(item.source, 'official');

    for (const field of FIELDS.filter(name => ![
      'summary', 'meaning', 'intensity', 'enabled', 'source',
    ].includes(name))) {
      assert.ok(Array.isArray(item[field]), hash + ' 的 ' + field + ' 必须是数组');
      for (const value of item[field]) {
        assert.equal(typeof value, 'string', hash + ' 的 ' + field + ' 含非字符串');
        assert.ok(value.trim(), hash + ' 的 ' + field + ' 含空字符串');
      }
      assert.equal(new Set(item[field]).size, item[field].length, hash + ' 的 ' + field + ' 含重复值');
    }

    for (const field of REQUIRED_LISTS) {
      assert.ok(item[field].length > 0, hash + ' 的 ' + field + ' 不能为空');
    }
    assert.ok(item.keywords.length >= 3, hash + ' 的 keywords 不足以支持检索');
    assert.ok(item.useWhen.length >= 1 && item.avoidWhen.length >= 1,
      hash + ' 必须同时给出适用与避用场景');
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
