'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { setTimeout: pause } = require('node:timers/promises');
const { startServer } = require('../server');
const location = require('../src/services/location');
const { loadConfig, LEGACY_SAMPLING } = require('../src/infra/config');
const { createTrace } = require('../src/core/trace');
const { applyConfigPatch, publicConfig } = require('../src/infra/configPatch');

function fixture(t, config) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-reload-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 }));
  const file = path.join(root, 'config.json');
  fs.writeFileSync(file, JSON.stringify(config));
  return { root, file };
}

test('旧版配置里的关、false 和 0 与表单开关一致，缺省仍用原值', t => {
  const { root, file } = fixture(t, {});
  for (const value of [false, 'false', '关', '0', 0, true, 'true', '开', 1, undefined]) {
    fs.writeFileSync(file, JSON.stringify({
      log: { trace: value, traceRaw: value }, env: { autoDetect: value },
    }));
    const { config } = publicConfig(loadConfig({ root, env: {} }));
    const expected = [true, 'true', '开', 1, undefined].includes(value);
    assert.deepEqual([config.log.trace, config.log.traceRaw, config.env.autoDetect],
      [expected, expected, expected], String(value));
  }
});

test('热重载旧采样配置不把迁移结果写入另一轮编辑的文件', t => {
  const { root, file } = fixture(t, { deepseek: { temperature: 0.3 } });
  const stored = fs.readFileSync(file, 'utf8');
  loadConfig({ root, env: {}, fileSnapshot: { deepseek: { ...LEGACY_SAMPLING } } });
  assert.equal(fs.readFileSync(file, 'utf8'), stored);
});

test('关闭追踪后仍按既有期限清理旧原文，不创建新记录', t => {
  const { root } = fixture(t, {});
  let enabled = true;
  let now = Date.now();
  const trace = createTrace({ dataDir: root, enabled: () => enabled, raw: true, now: () => now });
  const input = { msg: { text: 'synthetic' }, decision: { action: 'ignore' } };
  trace.record(input);
  assert.equal(fs.readdirSync(trace.rawDir).length, 1);
  fs.writeFileSync(path.join(trace.rawDir, 'keep.txt'), 'unrelated');
  enabled = false;
  now += 25 * 3600 * 1000;
  assert.equal(trace.record(input), null);
  assert.deepEqual(fs.readdirSync(trace.rawDir), ['keep.txt']);
});

test('配置写完后遇到并发编辑，不能用半份文件的默认值重新开启原文记录', t => {
  const { root, file } = fixture(t, { log: { traceRaw: false } });
  const config = loadConfig({ root, env: {} });
  const read = fs.readFileSync;
  let reads = 0;
  t.mock.method(fs, 'readFileSync', (name, ...args) => {
    if (name === file && ++reads > 1) return '{';
    return read(name, ...args);
  });
  applyConfigPatch({ config, offlineConfiguration: true, logger: { info() {} } },
    { 'log.level': 'warn' });
  assert.equal(config.log.traceRaw, false);
  assert.equal(config.log.level, 'warn');
});

test('错误的整段设置不会绕过开关校验或把已关闭的记录和定位恢复为默认开启', t => {
  const { root, file } = fixture(t, {
    log: { trace: false, traceRaw: false }, env: { autoDetect: false },
  });
  const config = loadConfig({ root, env: {} });
  const runtime = { config, offlineConfiguration: true, logger: { info() {} } };
  const initial = fs.readFileSync(file, 'utf8');
  for (const patch of [{ log: null }, { env: '{}' }, { log: 'null' }, { env: [] }]) {
    assert.throws(() => applyConfigPatch(runtime, patch), { statusCode: 400 });
    assert.equal(fs.readFileSync(file, 'utf8'), initial);
  }
  for (const bad of [null, 'invalid', []]) {
    fs.writeFileSync(file, JSON.stringify({ log: bad, env: bad }));
    const invalidGroup = loadConfig({ root, env: {} });
    assert.deepEqual([invalidGroup.log.trace, invalidGroup.log.traceRaw, invalidGroup.env.autoDetect],
      [false, false, false]);
    fs.writeFileSync(file, JSON.stringify({
      log: { trace: bad, traceRaw: bad }, env: { autoDetect: bad },
    }));
    const loaded = loadConfig({ root, env: {} });
    assert.deepEqual([loaded.log.trace, loaded.log.traceRaw, loaded.env.autoDetect], [false, false, false]);
  }
});

test('修复损坏的设置组时，只打开用户明确选择的开关', t => {
  const { root, file } = fixture(t, {});
  const read = () => loadConfig({ root, env: {} });
  for (const malformed of [null, [], false, 'bad']) {
    fs.writeFileSync(file, JSON.stringify({ log: malformed, env: malformed }));
    const runtime = { config: read(), offlineConfiguration: true, logger: { info() {} } };
    applyConfigPatch(runtime, { 'log.level': 'warn', 'env.timezone': 'UTC' });
    for (const cfg of [runtime.config, read()]) {
      assert.deepEqual([cfg.log.trace, cfg.log.traceRaw, cfg.env.autoDetect], [false, false, false]);
    }
    applyConfigPatch(runtime, { 'log.trace': true });
    assert.equal(read().log.trace, true);
    assert.equal(read().log.traceRaw, false);
  }
});

// 4.9 为每个内核创建服务，替换工厂内部的系统探测，不触碰默认实例或真实位置。
function mockProbe(t) {
  const probe = location.createLocationService({ detect: async () => null });
  t.mock.method(location, 'createLocationService', () => probe);
  return probe;
}

test('关闭服务也停止本次定位任务', async t => {
  const { root } = fixture(t, { features: { envContext: true }, env: { autoDetect: true } });
  let stopped = 0;
  t.mock.method(mockProbe(t), 'startAutoProbe', () => async () => { stopped++; });
  const app = await startServer({ root, env: { WHALE_LOG_FILE: '' }, port: 0 });
  await app.close();
  assert.equal(stopped, 1);
});

test('表单保存、手动替换配置与恢复默认共用同一份生效状态', async t => {
  const start = t.mock.method(mockProbe(t), 'startAutoProbe');
  const { root, file } = fixture(t, {
    server: { port: 0, openBrowser: false },
    env: { autoDetect: true, DEEPSEEK_MODEL: 'old-file-value' },
    features: { envContext: true, memorySnapshot: false },
    log: { level: 'error', trace: true, traceRaw: true },
  });
  const env = { WHALE_LOG_FILE: '', DEEPSEEK_MODEL: 'inherited-model' };
  const app = await startServer({ root, env, port: 0, openBrowser: false });
  t.after(() => app.close());
  const { config, bot } = app.runtime;
  const trace = bot.trace;
  assert.equal(start.mock.callCount(), 1);
  const post = async (suffix, body) => {
    const res = await fetch(app.url + '/api/config' + suffix, {
      method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body),
    });
    assert.equal(res.status, 200);
    return (await res.json()).config;
  };
  const record = msgId => trace.record({
    msg: { platform: 'wechat', chatId: 'fixture', msgId, text: 'synthetic-' + msgId },
    decision: { action: 'ignore', reason: 'fixture' },
  });
  const before = record('before');
  assert.ok(fs.existsSync(path.join(trace.rawDir, before.fp + '.json')));
  const saved = await post('', { patch: { 'log.traceRaw': false, 'log.level': 'warn' } });
  assert.equal(saved.log.traceRaw, false);
  const after = record('after');
  assert.ok(after);
  assert.equal(fs.existsSync(path.join(trace.rawDir, after.fp + '.json')), false);
  assert.equal(start.mock.callCount(), 1);
  assert.equal(config.deepseek.model, env.DEEPSEEK_MODEL);

  const next = JSON.parse(fs.readFileSync(file, 'utf8'));
  next.log.trace = 'false';
  next.env = { autoDetect: 'off', timezone: 'UTC' };
  fs.writeFileSync(file + '.new', JSON.stringify(next));
  fs.renameSync(file + '.new', file);
  // 以这次替换独有的值等到真实 fs.watch 回调完成，不依赖固定延时。
  for (let i = 0; i < 120 && config.env.timezone !== 'UTC'; i++) await pause(50);
  assert.equal(config.env.timezone, 'UTC');
  assert.equal(record('disabled'), null);
  assert.equal(config.env.autoDetect, false);
  assert.equal(start.mock.callCount(), 2);
  assert.equal(Object.hasOwn(config.env, 'DEEPSEEK_MODEL'), false);
  assert.equal(config.deepseek.model, loadConfig({ root, env }).deepseek.model);
  const current = await (await fetch(app.url + '/api/config')).json();
  assert.deepEqual(current.config.env, { autoDetect: false, location: '', timezone: 'UTC' });
  assert.equal(current.config.log.trace, false);
  assert.equal(current.config.log.traceRaw, false);

  const restored = await post('/reset', { paths: ['log.trace', 'log.traceRaw'] });
  assert.equal(restored.log.trace, true);
  assert.equal(restored.log.traceRaw, true);
  const resumed = record('resumed');
  assert.ok(fs.existsSync(path.join(trace.rawDir, resumed.fp + '.json')));
  assert.equal(fs.readdirSync(trace.rawDir).length, 2);
});
