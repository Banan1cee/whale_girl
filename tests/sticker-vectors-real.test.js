'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { performance } = require('node:perf_hooks');
const { rank, vectorize } = require('../src/core/stickerVectors');
const descriptions = require('../src/adapters/stickerDescriptions.json');
const manifest = require('../assets/stickers/manifest.json');

const fileByHash = new Map(manifest.files.map(row => [row.sha256, row.file]));
const rows = Object.entries(descriptions).map(([hash, metadata]) => {
  assert.ok(fileByHash.has(hash), '官方语义必须对应清单中的真实图片');
  const file = fileByHash.get(hash);
  const label = file.split('/')[0];
  return {
    id: file,
    name: file.split('/').pop(),
    label,
    emotion: label,
    hash,
    metadata,
    vector: vectorize(metadata),
  };
});

test('真实 61 张官方图覆盖五分类，指定动作与安慰场景可区分', () => {
  assert.equal(manifest.files.length, 61);
  assert.equal(rows.length, 61);
  assert.deepEqual([...new Set(rows.map(row => row.label))].sort(),
    ['华法林', '大肥鱼', '开心', '傲娇', '炸毛'].sort());

  const punch = rank(rows, '大肥鱼挥拳');
  assert.ok(punch[0]?.hash.startsWith('14c85198'));
  assert.match(punch[0].reasons.join(' '), /挥拳/);

  for (const query of ['我需要安慰', '我已经很难过了', '刚失恋很难过', '我想要一个拥抱']) {
    const hits = rank(rows, query);
    assert.ok(hits[0]?.hash.startsWith('dc83bf34'), query + ' 命中了 ' + hits[0]?.metadata.summary);
    assert.ok(hits.length <= 3);
  }
});

test('严肃道歉和 metadata.avoidWhen 能压住玩闹、庆祝与镜像负面情绪', () => {
  assert.deepEqual(rank(rows, '严肃道歉'), []);
  assert.deepEqual(rank(rows, '对方正在难过，不要打趣'), []);
  assert.deepEqual(rank(rows, '这是严肃道歉，别发庆祝表情'), []);
  assert.deepEqual(rank(rows, '傲娇，真实冲突，认真道歉'), []);
  assert.equal(rank(rows, '笨蛋，认真道歉').some(hit => hit.hash.startsWith('222d033a')), false);
});

test('一万张已建向量的图库仍能在一轮内完成检索', () => {
  const tenThousand = Array.from({ length: 10_000 }, (_, index) => {
    const base = rows[index % rows.length];
    return {
      ...base,
      id: base.id + '?fixture=' + index,
      hash: index.toString(16).padStart(64, '0'),
    };
  });
  const started = performance.now();
  const hits = rank(tenThousand, '我需要安慰');
  const elapsed = performance.now() - started;
  assert.ok(hits.length >= 1 && hits.length <= 3);
  assert.ok(elapsed < 1_500, '一万张检索耗时 ' + elapsed.toFixed(1) + 'ms');
});

test('明确角色、动作、配字和避免场景约束全部候选', () => {
  for (const text of ['大肥鱼挥拳鼓励我', '发一张写着BREAK THROUGH IMPACT的表情包']) {
    assert.deepEqual(rank(rows, text).map(i => i.hash.slice(0, 8)), ['14c85198']);
  }
  assert.deepEqual(rank(rows, '华法林挥拳'), []);
  assert.deepEqual(rank(rows, '对方正在悲伤，大肥鱼挥拳'), []);
  for (const text of ['我需要安慰', '不开心', '我已经很难过了']) {
    const hits = rank(rows, text);
    assert.ok(hits.length > 0);
    assert.ok(hits.every(i => !/求安慰|庆祝|祝贺/.test(i.metadata.intent.join(' '))));
  }
  assert.ok(rank(rows, '发个表情包').length > 0);
  assert.deepEqual(rank(rows, '发个表情包', { strict: true }), []);
});
