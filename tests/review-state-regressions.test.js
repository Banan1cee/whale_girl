'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { ReminderService } = require('../src/services/reminderService');
const { Store, readStoreFile } = require('../src/memory/store');
const backup = require('../src/memory/backup');
const { startServer } = require('../server');

function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-round2-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 }));
  const config = { paths: { dataDir: path.join(root, 'data') }, reminder: { enabled: true, maxPerDay: 0 } };
  const clock = { ms: Date.now() };
  const make = () => new ReminderService(config, { now: () => clock.ms });
  return { root, config, clock, make };
}
function add(svc, clock, text = '开会') { return svc.add({ wxid: 'wx-test', text, at: clock.ms + 1000 }); }

test('命令行直接恢复备份也不能重放恢复前的旧增量', t => {
  const { root } = fixture(t); const file = path.join(root, 'data', 'store.json');
  const store = new Store({ file });
  store.appendMessage('old', { role: 'user', text: '不应复活' }); store.flush();
  // 模拟正常退出前的文件状态；恢复在离线工具内进行。
  if (store.saveTimer) { clearTimeout(store.saveTimer); store.saveTimer = null; }
  backup.restoreFrom(root, { kind: 'whale-girl-memory', files: { store: { sessions: {}, stats: { messages: 0, replies: 0 }, digest: [] } } });
  assert.deepEqual(readStoreFile(file).sessions, {});
});

test('非法备份内容在写盘前拒绝，不得以 null 或数组覆盖现有数据', t => {
  const { root } = fixture(t); fs.mkdirSync(path.join(root, 'data'));
  const file = path.join(root, 'data', 'settings.json'); fs.writeFileSync(file, '{"userName":"保留"}');
  for (const files of [{ settings: null }, { settings: [] }, { store: null }, { store: { sessions: [] } }, { store: { sessions: { bad: null } } }, { unexpected: {} }]) {
    assert.throws(() => backup.restoreFrom(root, { kind: 'whale-girl-memory', files }));
    assert.equal(fs.readFileSync(file, 'utf8'), '{"userName":"保留"}');
  }
});

test('记忆 v2 的正文、导出与恢复 HTTP 入口保持关闭', async t => {
  const { root } = fixture(t);
  fs.writeFileSync(path.join(root, 'config.json'), JSON.stringify({ server: { openBrowser: false }, watchConfig: false }));
  const inst = await startServer({ root, env: {}, port: 0, openBrowser: false });
  t.after(() => inst.close());
  for (const route of ['/api/memory', '/api/memory/export', '/api/memory/info']) {
    assert.equal((await fetch(inst.url + route)).status, 404);
  }
  assert.equal((await fetch(inst.url + '/api/memory/restore', { method:'POST', headers:{'content-type':'application/json'}, body:'{}' })).status, 404);
});

test('恢复不同服务商的脱敏设置，不得合入当前服务商的 Key', t => {
  const { root } = fixture(t); const dir = path.join(root, 'data'); fs.mkdirSync(dir);
  fs.writeFileSync(path.join(dir, 'settings.json'), JSON.stringify({ provider: 'deepseek', apiKey: 'sk-local-deepseek', keys: { deepseek: 'sk-local-deepseek' } }));
  backup.restoreFrom(root, { kind: 'whale-girl-memory', files: { memory: {}, settings: { provider: 'zhipu' } } });
  const settings = JSON.parse(fs.readFileSync(path.join(dir, 'settings.json'), 'utf8'));
  assert.equal(settings.apiKey, '');
  assert.equal(settings.keys.deepseek, 'sk-local-deepseek');
});
