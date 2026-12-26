'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { Store } = require('../src/memory/store');
const backup = require('../src/memory/backup');
const { DAY_MS } = require('../src/memory/constants');

function temp(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'memory-snapshot-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  return root;
}

function seed(t, archived = false) {
  const root = temp(t);
  const store = new Store({ file: path.join(root, 'data', 'store.json') });
  try {
    store.appendMessage('demo', { role: 'user', uid: 'user', text: '合成样例' });
    if (archived) {
      store.addNote('demo', 'user', '喜欢茶');
      assert.deepEqual(store.chatStore.archiveIdle(Date.now() + 181 * DAY_MS), ['demo']);
    }
  } finally { store.close(); }
  return root;
}

test('全部聊天已归档但仍有长期偏好，恢复前的快照可完整回退', (t) => {
  const root = seed(t, true);
  const old = backup.collect(root);
  assert.deepEqual(backup.summarize(old), { sessions: 0, messages: 0, notes: 1 });
  const result = backup.restoreFrom(root, backup.collect(seed(t)));
  assert.equal(backup.summarize(backup.collect(root)).notes, 0);
  const snapshots = backup.listBackups(root);
  assert.equal(snapshots.length, 1);
  assert.match(snapshots[0].name, /before-restore/);
  assert.equal(snapshots[0].notes, 1);
  assert.equal(result.snapshotCreated, true);
  backup.restoreFromFile(root, snapshots[0].file);
  assert.deepEqual(backup.collect(root).files.memory, old.files.memory);
});

test('不计入 notes 的主体记录也要备份，手动与自动快照都能恢复', (t) => {
  const root = temp(t);
  const dir = path.join(root, 'data', 'memory', 'subjects');
  fs.mkdirSync(dir, { recursive: true });
  const body = JSON.stringify({ records: [{ kind: 'trait', text: '示例特征', state: 'archived', pinned: true }] });
  fs.writeFileSync(path.join(dir, 'aaaaaaaaaaaaaaaa.json'), body);
  for (const reason of ['startup', 'manual']) {
    const file = backup.writeSnapshot(root, reason);
    assert.ok(file);
    const fresh = temp(t);
    backup.restoreFromFile(fresh, file);
    assert.equal(backup.collect(fresh).files.memory['subjects/aaaaaaaaaaaaaaaa.json'], body);
  }
});

test('空目录和仅有初始化清单的新库不生成不可用的快照', (t) => {
  const root = temp(t);
  assert.equal(backup.writeSnapshot(root, 'manual'), null);
  new Store({ file: path.join(root, 'data', 'store.json') }).close();
  assert.equal(backup.writeSnapshot(root, 'manual'), null);
  assert.equal(backup.writeSnapshot(root, 'startup'), null);
  assert.deepEqual(backup.listBackups(root), []);
  assert.equal(backup.restoreFrom(root, backup.collect(seed(t))).snapshotCreated, false);
});

test('旧主体文件读取失败时停止恢复，不能拿不完整的快照替换旧库', (t) => {
  const root = seed(t, true);
  const old = backup.collect(root).files.memory;
  const source = backup.collect(seed(t));
  const read = fs.readFileSync;
  const fault = t.mock.method(fs, 'readFileSync', (name, ...args) => {
    if (path.basename(path.dirname(name)) === 'subjects') throw Object.assign(new Error('模拟读取失败'), { code: 'EIO' });
    return read(name, ...args);
  });
  assert.throws(() => backup.restoreFrom(root, source), { code: 'EIO' });
  fault.mock.restore();
  assert.deepEqual(backup.collect(root).files.memory, old);
});

test('恢复前快照落盘内容不符，即使文件存在也必须保留旧库', (t) => {
  const root = seed(t);
  const old = backup.collect(root).files.memory;
  const source = backup.collect(seed(t, true));
  const write = fs.writeFileSync;
  t.mock.method(fs, 'writeFileSync', (file, body, ...args) => {
    if (String(file).includes('before-restore')) body = '{}';
    return write(file, body, ...args);
  });
  assert.throws(() => backup.restoreFrom(root, source), /快照/);
  assert.deepEqual(backup.collect(root).files.memory, old);
  assert.equal(backup.listBackups(root).length, 0);
});

test('旧备份时间晚于系统时钟时，轮转仍保留刚创建的恢复前快照', (t) => {
  const root = seed(t);
  const dir = backup.backupDir(root);
  fs.mkdirSync(dir);
  for (let i = 0; i < backup.KEEP; i++) {
    const file = path.join(dir, 'memory-old-' + i + '.json');
    fs.writeFileSync(file, '{}');
    const future = new Date(Date.now() + DAY_MS);
    fs.utimesSync(file, future, future);
  }
  backup.restoreFrom(root, backup.collect(seed(t, true)));
  const snapshots = backup.listBackups(root);
  assert.equal(snapshots.length, backup.KEEP);
  assert.ok(snapshots.some((s) => s.name.includes('before-restore') && s.sessions === 1));
});

test('旧包只有空记忆标记和设置时保留当前记忆，空包直接拒绝', (t) => {
  const root = seed(t, true);
  const old = backup.collect(root).files.memory;
  const empty = { kind: 'whale-girl-memory', files: { memory: {} } };
  assert.throws(() => backup.restoreFrom(root, empty), /没有可恢复的记忆/);
  empty.files.settings = { userName: '新称呼' };
  assert.deepEqual(backup.restoreFrom(root, empty).restored, ['settings.json']);
  assert.deepEqual(backup.collect(root).files.memory, old);
});

test('恢复旧版库时快照保存实际被覆盖的 store.json', (t) => {
  const root = temp(t);
  const data = path.join(root, 'data');
  fs.mkdirSync(data);
  const file = path.join(data, 'store.json');
  const old = { sessions: { old: { messages: [{ text: '旧记录' }] } } };
  fs.writeFileSync(file, JSON.stringify(old));
  backup.restoreFrom(root, { kind: 'whale-girl-memory', version: 1, files: { store: { sessions: {} } } });
  assert.deepEqual(JSON.parse(fs.readFileSync(file, 'utf8')), { sessions: {} });
  const snapshots = backup.listBackups(root);
  assert.equal(snapshots.length, 1);
  backup.restoreFromFile(root, snapshots[0].file);
  assert.deepEqual(JSON.parse(fs.readFileSync(file, 'utf8')), old);
});
