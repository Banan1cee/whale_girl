'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const { Store } = require('../src/memory/store');
const records = require('../src/memory/recordStore');

function setup(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'memory-tail-'));
  const file = path.join(root, 'data', 'store.json');
  let store = new Store({ file });
  t.after(() => {
    store.close();
    fs.rmSync(root, { recursive: true, force: true });
  });
  return { root, store, reopen() {
    store.close();
    return (store = new Store({ file }));
  } };
}

function breakTail(file, incomplete) {
  if (incomplete) fs.appendFileSync(file, '{"text":"未完成');
  else fs.truncateSync(file, fs.statSync(file).size - 1);
  return fs.readFileSync(file);
}

for (const incomplete of [true, false]) {
  const label = incomplete ? '尾行写到一半' : '完整尾行缺换行';
  test('原文：' + label + '，再次重启后仍保留新消息且不改原字节', (t) => {
    const db = setup(t);
    db.store.appendMessage('demo', { role: 'user', text: '首条' });
    const file = path.join(db.store.chatStore.chats.get('demo').dir, 'messages.jsonl');
    db.store.close();
    const prefix = breakTail(file, incomplete);
    const next = db.reopen();
    next.appendMessage('demo', { role: 'assistant', text: '后续' });
    next.appendMessage('demo', { role: 'user', text: '第三条' });
    assert.deepEqual(db.reopen().messages('demo', 10).map((m) => m.text), ['首条', '后续', '第三条']);
    const bytes = fs.readFileSync(file);
    assert.deepEqual(bytes.subarray(0, prefix.length), prefix);
    assert.equal(bytes[prefix.length], 10);
    assert.equal(bytes.includes('\n\n'), false);
  });

  test('时间线：' + label + '，新批次可读且重试不重复', (t) => {
    const { root } = setup(t);
    const file = records.timelinePath(root);
    const event = (id) => ({ id, kind: 'event', text: id });
    records.appendTimeline(root, event('first'));
    const prefix = breakTail(file, incomplete);
    const batch = [event('second'), event('third')];
    assert.equal(records.appendTimeline(root, batch), 2);
    assert.deepEqual(records.readTimeline(root).map((r) => r.id), ['first', 'second', 'third']);
    assert.equal(records.appendTimeline(root, batch), 0);
    assert.deepEqual(fs.readFileSync(file).subarray(0, prefix.length), prefix);
  });
}

test('原文：写入中断后同一实例重试也能恢复行边界', (t) => {
  const db = setup(t);
  const say = (text) => db.store.appendMessage('demo', { role: 'user', text });
  say('首条');
  const chat = db.store.chatStore.chats.get('demo');
  const write = fs.writeSync;
  // 不同 Node 版本会对 UTF-8 整段写入走独立的原生路径。
  const stubs = ['writeSync', 'writeFileSync'].map((name) => {
    const original = fs[name];
    return t.mock.method(fs, name, function (fd, ...args) {
      if (fd !== chat.fd) return original(fd, ...args);
      write(fd, '{"seq":');
      throw Object.assign(new Error('模拟写盘中断'), { code: 'ENOSPC' });
    });
  });
  assert.throws(() => say('未完成'), { code: 'ENOSPC' });
  for (const stub of stubs) stub.mock.restore();
  say('恢复后');
  assert.deepEqual(db.reopen().messages('demo', 10).map((m) => m.text), ['首条', '恢复后']);
});
