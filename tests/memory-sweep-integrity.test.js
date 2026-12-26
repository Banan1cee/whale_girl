'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { Store } = require('../src/memory/store');
const { LIMITS, DAY_MS } = require('../src/memory/constants');
const recordStore = require('../src/memory/recordStore');
const record = require('../src/memory/record');

const now = 1790000000000;

function setup(t, limits = {}) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'memory-sweep-'));
  const store = new Store({ file: path.join(root, 'data', 'store.json'), now: () => now, limits });
  t.after(() => {
    store.close();
    fs.rmSync(root, { recursive: true, force: true });
  });
  store.appendMessage('demo', { role: 'user', uid: 'member', text: '测试' });
  store.flush();
  const chat = store.chatStore.chats.get('demo');
  const scope = 'chat:' + chat.hash;
  const make = (id, overrides = {}) => record.makeRecord({
    id, text: id, kind: 'event', ts: now, scope, subject: 'member', ...overrides,
  });
  const read = () => recordStore.readTimeline(chat.dir);
  return { store, chat, scope, make, read };
}

test('事件上限只数本会话的活跃事件，已归档、删除和其他会话均不挤占', (t) => {
  const { store, chat, make, read } = setup(t, { maxEventsPerChat: 5 });
  const entries = [
    ...Array.from({ length: 4 }, (_, i) => make('active' + i)),
    ...Array.from({ length: LIMITS.maxEventsPerChat }, (_, i) =>
      make('archived' + i, { state: 'archived', archivedAt: now - 10 })),
    make('removed', { state: 'deleted' }),
    make('other', { scope: 'chat:123456789abcdef0', text: 'active0' }),
  ];
  recordStore.writeTimeline(chat.dir, entries);
  const spy = t.mock.method(recordStore, 'writeTimeline');
  assert.equal(store.sweep(now).evicted, 0);
  assert.equal(store.sweep(now).evicted, 0);
  assert.equal(spy.mock.callCount(), 0);
  assert.deepEqual(read(), entries);
});

test('事件和摘要各自降级，二次清理不重写、不虚报，内存视图同步失效', (t) => {
  const { store, chat, make, read } = setup(t, { maxEventsPerChat: 2, digestCap: 2 });
  const entries = [
    make('older', { importance: 0.1 }),
    make('important', { importance: 1 }),
    make('pin', { importance: 0.01, pinned: true, ts: now - 800 * DAY_MS }),
    make('old-digest', { kind: 'digest', ts: now - 100 }),
    make('new-digest', { kind: 'digest', ts: now }),
    make('pinned-digest', { kind: 'digest', pinned: true, ts: now - 500 * DAY_MS }),
    make('cold-digest', { kind: 'digest', state: 'archived', archivedAt: now - 200 }),
    make('other-digest', { kind: 'digest', scope: 'chat:123456789abcdef0' }),
  ];
  recordStore.writeTimeline(chat.dir, entries);
  const prior = store.chatStore.recordsOf(chat);
  const spy = t.mock.method(recordStore, 'writeTimeline');
  assert.equal(store.sweep(now).evicted, 2);
  const after = read();
  assert.equal(after.length, entries.length);
  assert.deepEqual(after.filter((r) => r.archivedAt === now).map((r) => r.id), ['older', 'old-digest']);
  assert.deepEqual(after.filter((r) => r.pinned), entries.filter((r) => r.pinned));
  assert.equal(store.sweep(now + DAY_MS).evicted, 0);
  assert.equal(spy.mock.callCount(), 1);
  assert.equal(store.chatStore._saveTimers.size, 0);
  assert.notEqual(store.chatStore.recordsOf(chat), prior);
  assert.deepEqual(store.chatStore.recordsOf(chat), after.filter((r) => r.scope === 'chat:' + chat.hash));
});

test('默认摘要上限只留最近 30 条活跃内容，早期摘要仍保留在时间线', (t) => {
  const { store, chat, make, read } = setup(t);
  const entries = Array.from({ length: LIMITS.digestCap + 4 }, (_, i) =>
    make('digest' + i, { kind: 'digest', ts: now - 100 + i }));
  recordStore.writeTimeline(chat.dir, entries);
  assert.equal(store.sweep(now).evicted, 4);
  const after = read();
  assert.equal(after.length, entries.length);
  assert.deepEqual(after.filter(r => r.state === 'active'), entries.slice(4));
});

test('多个同文置顶超过上限时原样保留；历史同文不得挡住新事件', (t) => {
  const { store, chat, make, read } = setup(t, { maxEventsPerChat: 1, digestCap: 1 });
  const pinned = [
    make('pin1', { pinned: true, text: '相同' }), make('pin2', { pinned: true, text: '相同' }),
    make('digest1', { kind: 'digest', pinned: true }), make('digest2', { kind: 'digest', pinned: true }),
  ];
  recordStore.writeTimeline(chat.dir, [...pinned, make('ordinary'), make('extra', { kind: 'digest' })]);
  assert.equal(store.sweep(now).evicted, 2);
  assert.deepEqual(read().filter(r => r.state === 'active'), pinned);
  assert.equal(store.sweep(now).evicted, 0);

  const old = make('old', { text: '同文', state: 'archived', ts: now - 400 * DAY_MS });
  const recent = make('new', { text: '同文' });
  recordStore.writeTimeline(chat.dir, [old, recent]);
  assert.equal(store.sweep(now).evicted, 0);
  assert.deepEqual(read(), [old, recent]);
});

test('清理话题、软删记录不越过会话或置顶边界，按删除时间保留 30 天', (t) => {
  const { store, chat, make } = setup(t);
  const longAgo = now - 100 * DAY_MS;
  const list = [
    make('thread', { kind: 'thread', open: true, ts: longAgo, pinned: true }),
    make('other', { kind: 'fact', state: 'deleted', ts: longAgo, scope: 'chat:123456789abcdef0' }),
    record.markDeleted(make('just', { kind: 'fact', ts: longAgo }), now),
    make('expired', { kind: 'fact', state: 'deleted', ts: longAgo }),
    make('close', { kind: 'thread', open: true, ts: longAgo }),
  ];
  recordStore.writeSubjects(store.memoryDir, 'member', list);
  const before = store.chatStore.recordsOf(chat);
  assert.equal(store.sweep(now).evicted, 1);
  const after = recordStore.readSubjects(store.memoryDir, 'member');
  assert.deepEqual(after.slice(0, 3), list.slice(0, 3));
  assert.equal(after.find(r => r.id === 'close').open, false);
  assert.equal(store.chatStore.recordsOf(chat).length, before.length - 1);
  assert.equal(store.sweep(now + 31 * DAY_MS).evicted, 1);
});

test('长期记录容量不足时只能降级未置顶项', () => {
  const list = ['a', 'b'].map(id => record.makeRecord({ id, text: id, pinned: true, ts: now - 900 * DAY_MS }));
  const current = record.makeRecord({ text: '最近', ts: now });
  const out = record.capRecords([...list, current], { cap: 1, now });
  assert.deepEqual(out.records.filter(r => r.state === 'active'), list);
  assert.equal(out.demoted.length, 1);
});

test('新话题关闭时立即限制活跃摘要，不必等下一轮定时清理', async (t) => {
  const { store, chat, make, read } = setup(t, { digestCap: 2 });
  const pinned = make('pinned', { kind: 'digest', pinned: true, ts: now - DAY_MS });
  const old = make('old', { kind: 'digest', ts: now - 1 });
  recordStore.writeTimeline(chat.dir, [pinned, old]);
  const result = await store.closeEpisode('demo');
  assert.equal(result.closed, true);
  const rows = read().filter((item) => item.kind === 'digest');
  assert.equal(rows.length, 3);
  assert.deepEqual(rows[0], pinned);
  assert.equal(rows[1].state, 'archived');
  assert.equal(rows[2].state, 'active');
  assert.equal(store.sweep(now).evicted, 0);
});
