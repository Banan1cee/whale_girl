'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { vectorize, cosine, rank } = require('../src/core/stickerVectors');

function item(hash, meaning, extra = {}) {
  const metadata = { meaning, enabled: true, source: 'manual', ...extra };
  return { id: hash + '.gif', hash, metadata, vector: vectorize(metadata) };
}

test('稀疏向量是有限数字组成的 JSON 对象，往返后仍可计算余弦相似度', () => {
  const vector = vectorize({ meaning: '一个温暖的抱抱', visibleText: ['HUG！'], intent: ['安慰'] });
  const copy = JSON.parse(JSON.stringify(vector));
  assert.deepEqual(copy, vector);
  assert.ok(Object.keys(copy).length && Object.values(copy).every(n => Number.isFinite(n) && n > 0));
  assert.ok(Math.abs(cosine(vector, copy) - 1) < 1e-10);
  assert.ok(cosine(copy, vectorize('想要拥抱')) > cosine(copy, vectorize('生气')));
  assert.deepEqual(vectorize('Ｈｕｇ！'), vectorize('hug'));
  assert.deepEqual(vectorize('   '), {});
  assert.equal(cosine({}, copy), 0);
  assert.equal(cosine(vectorize(''), {}), 0);
  assert.deepEqual(vectorize({ avoidWhen: ['拥抱'] }), {});
});

test('词表之外的中文短语、拉丁词和配字也可匹配，避免场景不会变成正向关键词', () => {
  const rows = [item('a', '今天吃炸鸡', { visibleText: ['Friday'], avoidWhen: ['生病'] })];
  assert.equal(rank(rows, '炸鸡好吃').length, 1);
  assert.equal(rank(rows, 'FRIDAY!').length, 1);
  assert.deepEqual(rank(rows, '生病了还要吃炸鸡'), []);
  assert.deepEqual(rank(rows, '生病'), []);
  assert.deepEqual(rank(rows, '天气预报'), []);
  assert.deepEqual(rank(rows, ''), []);
});

test('候选按内容去重，排除禁用和待标注，近期发过的降权，不改变输入', () => {
  const rows = [
    item('a', '庆祝成功'), item('a', '庆祝成功'), item('b', '庆祝成功'),
    item('c', '庆祝', { enabled: false }), item('d', '庆祝', { source: 'pending' }),
  ];
  const saved = JSON.stringify(rows);
  assert.deepEqual(rank(rows, '庆祝').map(i => i.hash), ['a', 'b']);
  assert.deepEqual(rank(rows, '庆祝', { recent: ['a'] }).map(i => i.hash), ['b', 'a']);
  assert.equal(JSON.stringify(rows), saved);
});

test('本轮意图优先，简短索图可参考上下文，否定开心时不选庆祝', () => {
  const rows = [item('a', '开心庆祝'), item('b', '抱抱安慰'), item('c', '夸奖')];
  assert.equal(rank(rows, '快夸夸我', { context: '想要抱抱' })[0].hash, 'c');
  assert.equal(rank(rows, '发个表情包', { context: '想要拥抱' })[0].hash, 'b');
  assert.equal(rank(rows, '今天不开心，求安慰')[0].hash, 'b');
  assert.deepEqual(rank([rows[0]], '不开心'), []);
});

test('预设可以按含义跨分类检索，能区分同一分类的用途', () => {
  const rows = Object.entries(require('../src/adapters/stickerDescriptions.json'))
    .map(([hash, metadata]) => ({ hash, metadata, vector: vectorize(metadata) }));
  for (const [query, prefix] of [
    ['快夸夸我，我考过啦', '14e77ef7'], ['我想要一个拥抱', 'dc83bf34'],
    ['一起庆祝胜利', '63081fd9'], ['亲亲我', '38ef8489'], ['满头问号', 'ba0d7cd0'],
    ['委屈得气哭了', 'a84f314f'], ['别看了！', 'd0aa64aa'],
  ]) {
    const options = rank(rows, query);
    assert.ok(options[0]?.hash.startsWith(prefix), query + ' 命中 ' + options[0]?.metadata.summary);
    assert.ok(options.length <= 3);
  }
  assert.deepEqual(rank(rows, '帮忙查明天的天气和温度'), []);
});
