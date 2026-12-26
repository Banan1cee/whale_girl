'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const { Store } = require('../src/memory/store');
const { DAY_MS } = require('../src/memory/constants');
const { readSubjects } = require('../src/memory/recordStore');
const { recall } = require('../src/memory');

const key = 'wechat:u:missing';
const uid = 'reader';

function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'memory-peek-'));
  const store = new Store({ file: path.join(root, 'data', 'store.json') });
  t.after(() => {
    store.close();
    fs.rmSync(root, { recursive: true, force: true });
  });
  return store;
}

for (const [name, read] of Object.entries({
  events: (s) => s.events(key),
  recentCareMessages: (s) => s.recentCareMessages(key),
  searchArchive: (s) => s.searchArchive(key, '测试'),
  profile: (s) => s.profile(key, uid, '临时').notes,
  listNotes: (s) => s.listNotes(key),
  buildContext: (s) => s.buildContext({ key, uid, name: '临时' }).recent,
  getState: (s) => s.getState(key).replyTimes,
  isDuplicate: (s) => s.isDuplicate(key, 'no-message') ? ['duplicate'] : [],
})) {
  test('未知会话的只读查询不创建目录、名册或延迟任务：' + name, (t) => {
    const store = fixture(t);
    assert.deepEqual(read(store), []);
    assert.deepEqual(fs.readdirSync(store.chatStore.chatRoot), []);
    assert.equal(store.chatStore.chats.size, 0);
    assert.equal(store.sessions.size, 0);
    assert.equal(store.chatStore._saveTimers.size, 0);
  });
}

test('不存在的会话更新或删除没有目标时不留下空目录', async (t) => {
  const store = fixture(t);
  assert.equal(store.displayName(key, uid, '临时'), '临时');
  assert.deepEqual(store.removeNote(key, uid, '测试'), { removed: 0, notes: [] });
  assert.deepEqual(store.touchNotes(key, uid, ['测试']), []);
  assert.equal(store.redactLastMessage(key), false);
  assert.equal(store.updateEvent(key, 1), null);
  assert.deepEqual(await store.closeEpisode(key), { closed: false, reason: 'no_episode' });
  store.setGeneratedTitle(key, '迟到的标题');
  assert.equal(store.summary().sessions, 0);
  assert.deepEqual(fs.readdirSync(store.chatStore.chatRoot), []);
  assert.equal(fs.existsSync(path.join(store.memoryDir, 'subjects')), false);
});

test('合并只读保护后仍不恢复已移除的跨会话共享接口', (t) => {
  const store = fixture(t);
  for (const method of ['audienceOf', 'sharedFor', 'promoteFact', 'revokeShared']) {
    assert.equal(typeof store[method], 'undefined', method);
  }
  assert.deepEqual(fs.readdirSync(store.chatStore.chatRoot), []);
});

test('已归档的聊天只读召回不复活，后续真正的微信写入仍可建档', (t) => {
  const store = fixture(t);
  store.appendMessage(key, { role: 'user', text: '旧内容', uid });
  assert.equal(store.sweep(Date.now() + 181 * DAY_MS).archived, 1);
  const ctx = recall(store, { key, uid, name: '临时', query: '旧内容', recallArchive: true,
    sharedPool: true, relationsEnabled: true, mentionedNames: ['测试'] });
  assert.deepEqual(ctx.recent, []);
  assert.equal(ctx.card.uid, uid);
  assert.equal(ctx.summary, '');
  assert.equal(store.summary().sessions, 0);
  assert.deepEqual(fs.readdirSync(store.chatStore.chatRoot), []);
  const session = store.ensureSession(key, { platform: 'wechat', chatType: 'private' });
  store.appendMessage(key, { role: 'user', text: '新内容', uid, msgId: 'new' });
  assert.equal(session.platform, 'wechat');
  assert.equal(store.isDuplicate(key, 'new'), true);
  assert.equal(store.getState(key), session.state);
  assert.equal(store.messages(key).length, 1);
  assert.equal(store.archiveCount(), 1);
});

test('查看人物和临时构建上下文不会重复计数、重命名或占用名册', (t) => {
  const store = fixture(t);
  store.appendMessage(key, { role: 'user', uid, name: '小蓝', text: '测试' });
  const chat = store.chatStore.chats.get(key);
  const before = structuredClone(chat.people);
  store.profile(key, uid, '别名');
  store.profile(key, 'missing', '新用户');
  store.buildContext({ key, uid: 'nobody', name: '临时' });
  assert.deepEqual(chat.people, before);
  store.reloadFromDisk();
  assert.deepEqual([...store.chatStore.chats.get(key).people.keys()], [uid]);
  assert.equal(store.displayName(key, uid), '小蓝');
});

for (const mode of ['archive', 'reset', 'redact']) {
  test('同一会话同一末序号不会召回旧索引：' + mode, (t) => {
    const store = fixture(t);
    const search = () => store.searchArchive(key, '北极星');
    store.appendMessage(key, { role: 'user', text: '北极星' });
    assert.equal(search().length, 1);
    if (mode === 'redact') {
      assert.equal(store.redactLastMessage(key, '隐藏'), true);
    } else {
      if (mode === 'archive') store.sweep(Date.now() + 181 * DAY_MS);
      else store.resetSession(key);
      store.appendMessage(key, { role: 'user', text: '红苹果' });
    }
    assert.deepEqual(search(), []);
  });
}

test('召回命中只更新当前会话的记录，不增加同一用户其他会话的热度', (t) => {
  const store = fixture(t);
  for (const k of ['one', 'two']) store.addNote(k, uid, '喜欢苹果');
  const other = store.chatStore.chats.get('two');
  const get = () => readSubjects(store.memoryDir, uid).find((r) => r.scope === 'chat:' + other.hash);
  const before = get();
  assert.ok(before);
  store.touchNotes('one', uid, ['喜欢苹果']);
  assert.deepEqual(get(), before);
});
