'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { loadConfig, ensureConfigFile } = require('../src/infra/config');
const { configPath } = require('../src/infra/configPath');

test('新安装写入 data，旧目录只读兼容，两份存在只认新路径', t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-config-path-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  fs.mkdirSync(path.join(root, 'config'));
  fs.writeFileSync(path.join(root, 'config/config.example.json'), '{"chat":{"maxBubbles":3}}');
  assert.equal(ensureConfigFile(root), path.join(root, 'data/config.json'));
  assert.equal(loadConfig({ root, env: {}, readOnly: true }).chat.maxBubbles, 3);
  const legacy = path.join(root, 'config.json');
  fs.writeFileSync(legacy, '{"chat":{"maxBubbles":7}}');
  assert.equal(loadConfig({ root, env: {}, readOnly: true }).chat.maxBubbles, 3);
  fs.unlinkSync(path.join(root, 'data/config.json'));
  assert.equal(configPath(root), legacy);
  assert.equal(loadConfig({ root, env: {}, readOnly: true }).chat.maxBubbles, 7);
  assert.equal(fs.existsSync(path.join(root, 'data/config.json')), false, '读取旧版不能擅自写盘');
});

test('新配置损坏不得静默回退旧配置，避免恢复过期账号和密钥', t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-config-invalid-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  fs.mkdirSync(path.join(root, 'data'));
  fs.writeFileSync(path.join(root, 'data/config.json'), '{broken');
  fs.writeFileSync(path.join(root, 'config.json'), '{}');
  const config = loadConfig({ root, env: {}, readOnly: true });
  assert.ok(config.configError);
  assert.equal(config.paths.configFile, path.join(root, 'data/config.json'));
});

test('Linux 首启和后续保存均使用私有配置，旧文件不被出厂设置覆盖', { skip: process.platform !== 'linux' }, t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-private-init-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const example = path.join(root, 'config', 'config.example.json');
  const env = { WHALE_CONFIG_HOME: path.join(root, '用户配置'), WHALE_DATA_HOME: path.join(root, '用户数据') };
  fs.mkdirSync(path.dirname(example));
  fs.writeFileSync(example, '{ "wechat": { "accountGuard": true } }\n');
  fs.chmodSync(example, 0o644);
  const old = process.umask(0o022);
  try {
    const file = ensureConfigFile(root, env);
    const mode = p => fs.statSync(p).mode & 0o777;
    assert.equal(mode(file), 0o600);
    assert.equal(mode(env.WHALE_CONFIG_HOME), 0o700);
    assert.deepEqual(fs.readFileSync(file), fs.readFileSync(example));
    const config = loadConfig({ root, env, readOnly: true });
    require('../src/infra/configWriter').saveConfigPatch(config, { 'reminder.maxPerDay': 7 });
    assert.equal(mode(file), 0o600);
    assert.equal(JSON.parse(fs.readFileSync(ensureConfigFile(root, env))).reminder.maxPerDay, 7);
    require('../src/infra/config').saveSettings(config, { model: 'test-model' });
    assert.equal(mode(env.WHALE_DATA_HOME), 0o700);
    assert.equal(mode(config.paths.settingsFile), 0o600);
    assert.equal(mode(example), 0o644);
  } finally {
    process.umask(old);
  }
});

test('Linux 首启不能覆盖并发写入的配置，不支持硬链接时仍保留私有权限', { skip: process.platform !== 'linux' }, t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-init-race-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const env = { WHALE_CONFIG_HOME: path.join(root, 'conf') };
  fs.mkdirSync(path.join(root, 'config'));
  fs.writeFileSync(path.join(root, 'config/config.example.json'), '{}');
  const file = path.join(env.WHALE_CONFIG_HOME, 'config.json');
  const link = fs.linkSync;
  t.mock.method(fs, 'linkSync', (source, target) => {
    assert.equal(target, file);
    fs.writeFileSync(target, '{"custom":true}', { flag: 'wx', mode: 0o600 });
    link(source, target);
  });
  assert.equal(ensureConfigFile(root, env), file);
  assert.equal(JSON.parse(fs.readFileSync(file)).custom, true);
  assert.deepEqual(fs.readdirSync(env.WHALE_CONFIG_HOME), ['config.json']);
  fs.unlinkSync(file);
  fs.linkSync.mock.mockImplementation(() => { throw Object.assign(new Error(), { code: 'EOPNOTSUPP' }); });
  assert.equal(ensureConfigFile(root, env), file);
  assert.equal(fs.readFileSync(file, 'utf8'), '{}');
  assert.equal(fs.statSync(file).mode & 0o777, 0o600);
  assert.deepEqual(fs.readdirSync(env.WHALE_CONFIG_HOME), ['config.json']);
});
