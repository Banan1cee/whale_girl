'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const test = require('node:test');
const { acquire } = require('../src/memory/dataLock');
const { resetDesktop } = require('../launcher_flutter/scripts/linux-reset.cjs');

function setup(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-reset-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const data = path.join(root, 'test data'), config = path.join(root, '测试配置');
  fs.mkdirSync(path.join(data, 'memory'), { recursive: true });
  fs.mkdirSync(config);
  fs.writeFileSync(path.join(data, 'memory', 'index.json'), '{}');
  fs.writeFileSync(path.join(data, 'settings.json'), '{"model":"old"}');
  fs.writeFileSync(path.join(data, 'untouched.txt'), 'ok');
  fs.writeFileSync(path.join(config, 'config.json'), '{"wechat":{"linuxSendEnabled":true}}');
  const run = () => resetDesktop({ WHALE_DATA_HOME: data, WHALE_CONFIG_HOME: config });
  return { root, data, config, run };
}

test('Linux 重置只归档本应用数据，旧配置可找回，默认禁止发送', { skip: process.platform !== 'linux' }, t => {
  const { run, data, config } = setup(t);
  fs.writeFileSync(path.join(config, 'voice-secret.key'), 'fixture');
  fs.writeFileSync(path.join(data, 'theme-startup.json'), '{"state":"failed"}');
  const result = run();
  assert.ok(result.backups.some(b => fs.existsSync(path.join(b, 'voice-secret.key'))));
  assert.equal(fs.existsSync(path.join(config, 'voice-secret.key')), false);
  assert.equal(fs.existsSync(path.join(data, 'theme-startup.json')), false);
  for (const dir of result.backups) assert.equal(fs.statSync(dir).mode & 0o777, 0o700);
  assert.equal(fs.existsSync(path.join(data, 'settings.json')), false);
  assert.equal(fs.existsSync(path.join(data, 'memory')), false);
  assert.ok(result.backups.some(b => fs.existsSync(path.join(b, 'memory', 'index.json'))));
  assert.ok(result.backups.some(b => fs.existsSync(path.join(b, 'config.json'))));
  assert.equal(fs.readFileSync(path.join(data, 'untouched.txt'), 'utf8'), 'ok');
  const file = path.join(config, 'config.json');
  assert.equal(fs.statSync(file).mode & 0o777, 0o600);
  assert.notEqual(JSON.parse(fs.readFileSync(file)).wechat.linuxSendEnabled, true);
});

test('重置在数据锁被占用、来源路径异常或目录是链接时拒绝操作', { skip: process.platform !== 'linux' }, t => {
  const { data, config, run, root } = setup(t);
  const lock = acquire({ dataDir: data, purpose: 'test' });
  try { assert.throws(run); } finally { lock.releaseSync(); }
  fs.symlinkSync(root, path.join(data, 'plugins'), 'dir');
  assert.throws(run);
  assert.throws(() => resetDesktop({ WHALE_DATA_HOME: os.homedir(), WHALE_CONFIG_HOME: config }));
  assert.ok(fs.existsSync(path.join(data, 'settings.json')));
  assert.equal(JSON.parse(fs.readFileSync(path.join(config, 'config.json'))).wechat.linuxSendEnabled, true);
});

test('重置归档当前实例的记录、账号和插件缓存，保留已有备份及同名前缀的用户文件', { skip: process.platform !== 'linux' }, t => {
  const { data, run } = setup(t);
  const files = [
    'whale.log', 'whale.log.1', 'PAUSED', 'accounts.json', 'contacts-cache.json', 'bridge-deliveries.json',
    'moments/publish-state.json', 'knowledge/store.json', 'media-cache/fixture', 'host-tasks.jsonl',
    'sticker-deliveries/fixture', 'sticker-packs/fixture', 'sticker-presets-state.json',
    'group-idle-state.json', 'care-state.json', 'share-state.json', 'startup-page.json', 'announcements-cache.json',
  ];
  const keep = ['whale.log.personal', 'backups/fixture.json', '.whale-reset-prior/voice-send.json'];
  for (const name of [...files, ...keep]) {
    const file = path.join(data, name);
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, 'fixture');
  }
  const result = run();
  assert.equal(result.ok, true);
  for (const name of files) {
    assert.ok(!fs.existsSync(path.join(data, name)), name);
    assert.ok(result.backups.some(b => fs.existsSync(path.join(b, name))), name);
  }
  for (const name of keep) assert.equal(fs.readFileSync(path.join(data, name), 'utf8'), 'fixture');
});

test('重建出厂配置在最后一步失败时原路恢复两个目录，不覆盖已存在的临时文件', { skip: process.platform !== 'linux' }, t => {
  const { data, config, run } = setup(t);
  const temporary = path.join(config, '.whale-default-' + process.pid);
  fs.writeFileSync(temporary, 'fixture');
  assert.throws(run, { code: 'EEXIST' });
  assert.equal(fs.readFileSync(temporary, 'utf8'), 'fixture');
  assert.equal(JSON.parse(fs.readFileSync(path.join(config, 'config.json'))).wechat.linuxSendEnabled, true);
  assert.equal(JSON.parse(fs.readFileSync(path.join(data, 'settings.json'))).model, 'old');
  assert.ok(fs.existsSync(path.join(data, 'memory', 'index.json')));
});
