'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = rel => fs.readFileSync(path.join(root, rel), 'utf8');

test('the installer ships the offline converter and import entry points', () => {
  const installer = read('installer/whale.iss');
  for (const entry of ['scripts\\migrate-memory.js', 'scripts\\migrate\\import-4.0.js']) {
    assert.ok(installer.includes(entry), entry);
  }
});

test('server and offline migration share one data-directory lock with crash-safe recovery', () => {
  const server = read('server.js');
  assert.match(server, /dataLock\.acquire\(\{ dataDir, purpose: 'server' \}\)/);
  assert.match(server, /listen 失败时服务从未对外可用[\s\S]*?releaseLock\(\)/);
  assert.match(server, /logger\.close\(\);[\s\S]*?releaseLock\(\)/, 'close 必须在 store/插件/HTTP teardown 之后释放');
  const migration = read('scripts/migrate-memory.js');
  assert.match(migration, /purpose: 'migration'/);
  assert.match(migration, /finally \{ lock\.releaseSync\(\); \}/);
  assert.match(migration, /dataLock\.inspect\(args\.dataDir\)/, '预览读前/读后查锁');
  const lock = read('src/memory/dataLock.js');
  assert.match(lock, /linkSync/, '锁文件必须原子创建且首行即完整 owner');
  assert.match(lock, /data\.lock\.recover/, '陈旧锁恢复需要单恢复者守卫');
  assert.match(lock, /data_lock_unknown/, '无法判定的锁必须 fail-closed');
  assert.match(lock, /data_lock_recovering/, '活守卫要能区分正常恢复中');
  assert.match(lock, /data_lock_guard_stale/, '死守卫必须 fail-closed 给人工诊断');
  assert.match(lock, /data_lock_guard_unknown/, '坏守卫必须 fail-closed');
  assert.doesNotMatch(lock, /setInterval|readHeartbeat|heartbeatAt/, '不能用心跳时间做恢复判断');
  assert.match(server, /isDataLockError/, 'server CLI 必须接住所有 data_lock_* 错误码');
});
