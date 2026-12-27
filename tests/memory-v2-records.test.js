'use strict';

/**
 * 记忆 v2 的记录模型（record.js）。
 *
 * 这一层的意义是「一条记忆只有一个答案」：层是字段、动作只有提升/降级/淘汰，
 * 记录按 chat scope 归属于产生它的会话。测试重点：
 *   1. 层的默认值必须由 kind 决定，不能各模块自己算；
 *   2. id 幂等：同一条消息重复写入命中同一个 id；
 *   3. scope 只认 chat: / subject:，旧记录里的跨会话字段读取时被忽略；
 *   4. capRecords 只降级不删除，且不改入参。
 */
const test = require('node:test');
const assert = require('node:assert/strict');

const record = require('../src/memory/record');
const { chatHash } = require('../src/memory/hash');

const CHAT_A = 'wechat:g:aaa';
const HASH_A = chatHash(CHAT_A);

function mk(over = {}) {
  return record.makeRecord({
    kind: 'fact',
    text: '小明不吃香菜',
    ts: 1760000000000,
    subject: 'wxid_x',
    source: { chatId: CHAT_A, messageIds: ['m_1'] },
    ...over,
  });
}

test('不再记录跨会话 audience：旧数据读取不报错且原样忽略该字段', () => {
  assert.equal('audience' in mk({ audience: 'private' }), false);
  const normalized = record.normalizeRecord({ ...mk(), audience: 'private' });
  assert.equal(normalized.text, '小明不吃香菜');
  assert.equal(normalized.scope, `chat:${HASH_A}`);
  assert.equal('audience' in normalized, false);
});
