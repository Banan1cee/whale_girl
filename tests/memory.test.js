'use strict';

/**
 * v2 物理存储：一个 chat 一个目录、原文追加、checkpoint、重启恢复、删除隔离。
 */
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const { Store } = require('../src/memory/store');
const { chatHash, personHash } = require('../src/memory/hash');

function tempStore() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-mem-v2-'));
  const file = path.join(dir, 'data', 'store.json');
  const store = new Store({ file, logger: null });
  return { store, dir, file, memoryDir: path.join(dir, 'data', 'memory') };
}

function cleanup(dir) {
  fs.rmSync(dir, { recursive: true, force: true, maxRetries: 8, retryDelay: 60 });
}

test('布局：data/memory/chats/<chatHash>/，没有全局用户目录', () => {
  const { store, memoryDir, dir } = tempStore();
  store.ensureSession('wechat:u:wxid_a', { platform: 'wechat', chatType: 'private' });
  store.appendMessage('wechat:u:wxid_a', { role: 'user', name: '小海', uid: 'u-a', text: '在吗' });
  store.flush();

  const hash = chatHash('wechat:u:wxid_a');
  const chatDir = path.join(memoryDir, 'chats', hash);
  assert.ok(fs.existsSync(path.join(chatDir, 'meta.json')), '要有 meta.json');
  assert.ok(fs.existsSync(path.join(chatDir, 'messages.jsonl')), '要有 messages.jsonl');
  assert.ok(fs.existsSync(path.join(chatDir, 'summary.json')), '要有 summary.json');
  const meta = JSON.parse(fs.readFileSync(path.join(chatDir, 'meta.json'), 'utf8'));
  assert.equal(meta.chatId, 'wechat:u:wxid_a', 'meta 保留原始 chatId');
  assert.ok(fs.existsSync(path.join(memoryDir, 'manifest.json')));
  assert.ok(!fs.existsSync(path.join(memoryDir, 'global')), '不能有全局记忆目录');
  assert.equal(personHash('u-a').length, 16);
  store.close();
  cleanup(dir);
});

test('损坏的半截行不会让整个聊天读不出来', () => {
  const { store, memoryDir, file, dir } = tempStore();
  store.appendMessage('k', { role: 'user', name: 'u', text: '完整的一条' });
  store.close();
  const target = path.join(memoryDir, 'chats', chatHash('k'), 'messages.jsonl');
  fs.appendFileSync(target, '{"seq":999,"role":"user"', 'utf8');

  const store2 = new Store({ file, logger: null });
  assert.equal(store2.messages('k', 5)[0].text, '完整的一条');
  store2.close();
  cleanup(dir);
});

test('resetSession 只删指定 chat 的物理目录', () => {
  const { store, memoryDir, dir } = tempStore();
  store.appendMessage('wechat:u:a', { role: 'user', name: 'u', text: 'a' });
  store.appendMessage('wechat:u:b', { role: 'user', name: 'u', text: 'b' });
  store.resetSession('wechat:u:a');
  assert.ok(!fs.existsSync(path.join(memoryDir, 'chats', chatHash('wechat:u:a'))));
  assert.ok(fs.existsSync(path.join(memoryDir, 'chats', chatHash('wechat:u:b'))));
  assert.equal(store.messages('wechat:u:a', 10).length, 0);
  assert.equal(store.messages('wechat:u:b', 10).length, 1);
  store.close();
  cleanup(dir);
});
