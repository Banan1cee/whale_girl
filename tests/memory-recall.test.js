'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');

const retrieval = require('../src/memory/retrieval');
const personCard = require('../src/memory/personCard');

const NOW = 1_700_000_000_000;

function cardWith(events, uid = 'u1') {
  const card = personCard.newCard({ chatId: 'wechat:u:a', uid, name: '小海', now: NOW });
  for (const ev of events) {
    personCard.addEvent(card, {
      date: ev.date || '2026-10-28',
      title: ev.title,
      summary: ev.summary,
      keywords: ev.keywords || [],
      participants: ev.participants || [uid],
      importance: ev.importance || 0.6,
      confidence: ev.confidence || 0.8,
      source: { chatId: 'wechat:u:a', messageIds: ev.ids || ['msg_1'] },
    }, { chatId: 'wechat:u:a', now: NOW });
  }
  return card;
}

test('participants 过滤：不是这个人参与的事件不注入', () => {
  const card = cardWith([
    { title: '别人的事', summary: '另一个人去体检', participants: ['u2'], keywords: ['体检'] },
    { title: '自己的事', summary: '自己去体检', participants: ['u1'], keywords: ['体检'] },
  ]);
  const picked = retrieval.selectEvents(card, { query: '体检', now: NOW, uid: 'u1' });
  assert.ok(picked.every((e) => e.participants.includes('u1')));
  assert.equal(picked.length, 1);
});
