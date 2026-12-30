'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');

const { normalizeInbound } = require('../src/adapters/gateway');
const { buildTurns } = require('../src/core/context');

for (const chatType of ['private', 'group']) {
  test(chatType + ' 主人历史保留完整问答，不按「我算不算」或「普通网友」删除上下文', () => {
    const history = [
      { role: 'user', text: '我跑完五公里了，我算不算入门了？' },
      { role: 'assistant', text: '五公里是个不错的起点。' },
      { role: 'user', text: '这本书的两个主角是什么关系？' },
      { role: 'assistant', text: '起初是普通网友。' },
      { role: 'assistant', text: '生成失败记录', error: true },
    ];
    const input = { chatType, text: '然后呢？', isMaster: true };
    const body = JSON.stringify(buildTurns(input, history));
    for (const row of history.slice(0, 4)) assert.ok(body.includes(row.text), row.text);
    assert.doesNotMatch(body, /生成失败记录/);
  });
}

test('管理员原始文本来源标记只接受本机桥接消息', () => {
  const payload = { chat_id: 'owner', chat_type: 'private', sender_id: 'wxid_owner', text: '禁言 测试群', content_source: 'text' };
  assert.equal(normalizeInbound({ ...payload, content_source: undefined }, 'wechat', { local: true }).contentSource, '');
  assert.equal(normalizeInbound(payload, 'wechat').contentSource, '');
  assert.equal(normalizeInbound(payload, 'wechat', { local: true }).contentSource, 'text');
  assert.equal(normalizeInbound({ ...payload, content_source: 'image' }, 'wechat', { local: true }).contentSource, '');
});
