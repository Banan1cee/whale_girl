'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const personCard = require('../src/memory/personCard');
const { Store } = require('../src/memory/store');

const NOW = 1_700_000_000_000;

function newCard(chatId = 'wechat:u:a', uid = 'u1') {
  return personCard.newCard({ chatId, uid, name: '小海', now: NOW });
}

test('模型撤回：未知或跨主体 ID 不会删除任何事实', () => {
  const card = newCard();
  const item = personCard.addPreference(card, {
    text: '对象喜欢吃米饼', key: '对象:food', subject: '对象', kind: 'preference', confidence: 0.9,
  }, { chatId: card.chatId, now: NOW });
  assert.equal(personCard.retractPreferences(card, ['not-an-id'], { chatId: card.chatId, now: NOW + 1 }), 0);
  assert.throws(
    () => personCard.retractPreferences(card, [item.id], { chatId: 'another-chat', now: NOW + 1 }),
    /跨聊天/,
  );
  assert.equal(personCard.activePreferences(card).length, 1);
});

test('跨聊天写卡直接拒绝', () => {
  const card = newCard('wechat:u:a');
  assert.throws(
    () => personCard.addPreference(card, { text: '喜欢猫' }, { chatId: 'wechat:g:g1', now: NOW }),
    /跨聊天/,
  );
  assert.throws(
    () => personCard.addEvent(card, {
      title: 'x', summary: 'y', source: { chatId: 'wechat:g:g1', messageIds: [] },
    }, { chatId: 'wechat:g:g1', now: NOW }),
    /跨聊天/,
  );
});

test('忘记：软删除 fact/event/thread，不物理删文件', () => {
  const card = newCard();
  personCard.addPreference(card, { text: '怕黑', confidence: 0.8 }, { chatId: card.chatId, now: NOW });
  personCard.addEvent(card, {
    title: '体检', summary: '明天去体检', participants: ['u1'], source: { chatId: card.chatId, messageIds: ['m1'] },
  }, { chatId: card.chatId, now: NOW });
  const removed = personCard.forget(card, '体检', NOW);
  assert.equal(removed, 1);
  assert.equal(personCard.activeEvents(card).length, 0);
  assert.ok(card.events[0].deleted, '软删除标记还在，方便审计');
});

test('Store：removeNote 只影响这个 chat 的这个人', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-forget-s-'));
  const store = new Store({ file: path.join(dir, 'data', 'store.json'), logger: null });
  store.addNote('wechat:u:a', 'u1', '怕黑');
  store.addNote('wechat:u:b', 'u1', '怕黑');
  const r = store.removeNote('wechat:u:a', 'u1', '怕黑');
  assert.equal(r.removed, 1);
  assert.equal(store.listNotes('wechat:u:a').length, 0);
  assert.equal(store.listNotes('wechat:u:b').length, 1);
  store.close();
  fs.rmSync(dir, { recursive: true, force: true, maxRetries: 8, retryDelay: 60 });
});
