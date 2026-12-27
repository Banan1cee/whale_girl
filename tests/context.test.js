'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');

const { normalizeInbound } = require('../src/adapters/gateway');

test('管理员原始文本来源标记只接受本机桥接消息', () => {
  const payload = { chat_id: 'owner', chat_type: 'private', sender_id: 'wxid_owner', text: '禁言 测试群', content_source: 'text' };
  assert.equal(normalizeInbound({ ...payload, content_source: undefined }, 'wechat', { local: true }).contentSource, '');
  assert.equal(normalizeInbound(payload, 'wechat').contentSource, '');
  assert.equal(normalizeInbound(payload, 'wechat', { local: true }).contentSource, 'text');
  assert.equal(normalizeInbound({ ...payload, content_source: 'image' }, 'wechat', { local: true }).contentSource, '');
});
