'use strict';

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { normalizeInbound } = require('../src/adapters/gateway');
const { matchMaster, isVerifiedOwner, masterTargetFacts } = require('../src/core/master');

const id = 'atspi:123456abcdef';
const cfg = (wxids = []) => ({ persona: { master: { names: ['示例称呼', '群友'], wxids } } });
const inbound = patch => normalizeInbound({
  chat_id: id, chat_type: 'private', nickname: '示例称呼', text: '合成消息',
  msg_id: id + ':1', sender_id: id, ...patch,
}, 'wechat');

test('旧版 AT-SPI 会话摘要不能当成个人凭据或主动主人的绑定', () => {
  const config = cfg([id]);
  const raw = { platform: 'wechat', senderId: id, senderName: '示例称呼' };
  assert.equal(isVerifiedOwner(config, raw), false);
  assert.equal(matchMaster(config, raw).isMaster, false);
  assert.equal(masterTargetFacts(config, id).isMaster, false);
  assert.equal(isVerifiedOwner(config, inbound()), false);
});

test('纯 AT-SPI 群保留会话与提及信息，不能借群标题认主人', () => {
  const message = inbound({ chat_type: 'group', chat_title: '示例称呼', at_me: true });
  assert.equal(message.chatId, id);
  assert.equal(message.chatTitle, '示例称呼');
  assert.equal(message.chatType, 'group');
  assert.equal(message.atMe, true);
  assert.equal(message.senderId, 'unknown');
  assert.equal(message.senderName, '');
  assert.equal(matchMaster(cfg(), message).isMaster, false);
});

test('匿名微信私聊保留显示名，但不能用昵称匹配主人或恢复管理权限', () => {
  for (const sender_id of ['unknown', id]) {
    const message = inbound({ sender_id });
    assert.equal(message.senderName, '示例称呼');
    assert.equal(matchMaster(cfg(), message).isMaster, false);
    assert.equal(isVerifiedOwner(cfg([id]), message), false);
  }
  assert.equal(matchMaster(cfg(), { platform: 'wechat', senderId: 'unknown', senderName: '群友' }).isMaster, false);
});

test('有真实绑定的微信桥和其他平台沿用原有判定', () => {
  const known = normalizeInbound({ sender_id: 'synthetic-owner', nickname: '另一称呼' }, 'wechat');
  assert.equal(isVerifiedOwner(cfg(['synthetic-owner']), known), true);
  assert.equal(matchMaster(cfg(), { platform: 'web', senderId: 'unknown', senderName: '示例称呼' }).isMaster, true);
});
