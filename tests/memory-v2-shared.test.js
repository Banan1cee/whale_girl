'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { personHash } = require('../src/memory/hash');
const { Store } = require('../src/memory/store');
const memory = require('../src/memory');

test('升级后忽略旧 shared 文件与开关，当前会话正常读取，旧文件原样保留', async t => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-legacy-shared-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const uid = 'wxid_test';
  const file = path.join(dir, 'shared', personHash(uid) + '.json');
  const original = JSON.stringify({ version: 1, uid, records: [{
    kind: 'preference', subject: uid, scope: 'shared:' + uid, audience: 'all',
    text: '旧会话限定的青柠薄荷茶', state: 'active', ts: Date.now(),
  }] });
  fs.mkdirSync(path.dirname(file));
  fs.writeFileSync(file, original);
  const store = new Store({ dir, file: path.join(dir, 'store.json'), logger: null });
  const key = 'wechat:g:fixture';
  const options = { key, uid, isGroup: true, name: '小海', query: '喝什么', sharedPool: true };
  try {
    store.appendMessage(key, { role: 'user', uid, name: '小海', text: '这次喝温水', ts: Date.now() });
    const mem = memory.recall(store, options);
    assert.ok(mem.recent.some(message => message.text === '这次喝温水'));
    assert.doesNotMatch(JSON.stringify(mem), /青柠薄荷茶|可以公开的信息/);
    assert.equal(mem.shared, undefined);
  } finally {
    await store.close();
  }
  assert.throws(() => memory.recall(store, options), { code: 'STORE_CLOSED' });
  assert.equal(fs.readFileSync(file, 'utf8'), original);
});
