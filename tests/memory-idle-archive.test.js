'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { Store } = require('../src/memory/store');
const { DAY_MS } = require('../src/memory/constants');

const key = 'demo';
const now = 1780000000000;
const later = now + 181 * DAY_MS;

function setup(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'memory-idle-'));
  const file = path.join(root, 'data', 'store.json');
  const open = () => new Store({ file, now: () => now });
  const store = open();
  t.after(() => {
    store.close();
    fs.rmSync(root, { recursive: true, force: true });
  });
  store.appendMessage(key, { role: 'user', text: '待归档' });
  const chat = store.chatStore.chats.get(key);
  return { store, open, chat, target: path.join(store.memoryDir, 'archive', chat.hash) };
}

test('闲置清理后等过防抖期并重新打开，不重建空会话', (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const { store, chat, open, target } = setup(t);
  store.flush();
  assert.equal(store.sweep(later).archived, 1);
  assert.equal(fs.existsSync(chat.dir), false);
  t.mock.timers.tick(750);
  assert.equal(fs.existsSync(chat.dir), false);
  assert.equal(store.chatStore._saveTimers.size, 0);
  assert.equal(fs.existsSync(path.join(target, 'messages.jsonl')), true);
  store.close();
  const reopened = open();
  try {
    assert.equal(reopened.sessions.has(key), false);
    assert.equal(reopened.sweep(later).archived, 0);
  } finally { reopened.close(); }
});

test('归档前刷出待写数据，旧后台对象不会覆盖同名新会话', (t) => {
  const { store, chat, target } = setup(t);
  const disk = store.chatStore;
  chat.title = '旧会话';
  disk.saveMeta(chat);
  assert.deepEqual(disk.archiveIdle(later), [key]);
  const saved = JSON.parse(fs.readFileSync(path.join(target, 'meta.json'), 'utf8'));
  assert.equal(saved.title, chat.title);
  assert.equal(saved.nextSeq, 2);
  assert.equal(disk._saveTimers.has(key), false);
  store.appendMessage(key, { role: 'user', text: '新会话' });
  store.flush();
  const current = fs.readFileSync(path.join(chat.dir, 'meta.json'));
  disk.saveMeta(chat, { immediate: true });
  disk.saveSummary(chat);
  disk.checkpoint(chat);
  assert.deepEqual(fs.readFileSync(path.join(chat.dir, 'meta.json')), current);
  assert.equal(fs.existsSync(path.join(chat.dir, 'checkpoints')), false);
});

test('原文刷盘未确认时不移动目录', (t) => {
  const { store, chat, target } = setup(t);
  const sync = fs.fsyncSync;
  const failure = t.mock.method(fs, 'fsyncSync', (fd) => {
    if (fd === chat.fd) throw new Error('模拟刷盘失败');
    return sync(fd);
  });
  assert.deepEqual(store.chatStore.archiveIdle(later), []);
  assert.equal(fs.existsSync(chat.dir), true);
  assert.equal(fs.existsSync(target), false);
  failure.mock.restore();
  assert.deepEqual(store.chatStore.archiveIdle(later), [key]);
});

for (const name of ['meta.json', 'summary.json']) {
  test('待写 ' + name + ' 失败时保留原目录和原文，恢复后能再次归档', (t) => {
    const { store, chat, target } = setup(t);
    const rename = fs.renameSync;
    const failure = t.mock.method(fs, 'renameSync', (src, dest) => {
      if (dest === path.join(chat.dir, name)) throw Object.assign(new Error('模拟写盘失败'), { code: 'EIO' });
      return rename(src, dest);
    });
    if (name === 'summary.json') {
      chat.summary.coveredThroughSeq = 1;
      chat.summary.text = '摘要尚未写入';
      store.chatStore.saveSummary(chat);
    }
    assert.equal(store.sweep(later).archived, 0);
    assert.equal(store.chatStore.chats.get(key), chat);
    assert.equal(fs.existsSync(target), false);
    assert.equal(store.messages(key, 5).length, 1);
    failure.mock.restore();
    assert.deepEqual(store.chatStore.archiveIdle(later), [key]);
    const file = JSON.parse(fs.readFileSync(path.join(target, name), 'utf8'));
    if (name === 'summary.json') assert.equal(file.text, chat.summary.text);
    else assert.equal(file.nextSeq, 2);
  });
}
