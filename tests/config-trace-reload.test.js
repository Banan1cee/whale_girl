'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { createRuntime } = require('../src/app');
const { applyConfigPatch, watchConfigFile } = require('../src/infra/configPatch');

function fixture(t, log = {}, contents) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-trace-reload-'));
  fs.writeFileSync(path.join(root, 'config.json'), contents ?? JSON.stringify({
    log, watchConfig: false, env: { autoDetect: false }, features: { memorySnapshot: false },
  }));
  const runtime = createRuntime({ root, env: { WHALE_LOG_FILE: '' }, loggerLevel: 'error' });
  t.after(async () => {
    runtime.stopConfigWatch?.();
    await runtime.stopLocationProbe?.();
    runtime.capabilities.close();
    await runtime.plugins.stop();
    runtime.scheduler.stopAll();
    runtime.moments.stopAutoRead();
    runtime.stickerService.stop();
    runtime.diary.stop();
    runtime.store.close();
    runtime.loopProbe?.stop();
    runtime.logger.close();
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 });
  });
  return runtime;
}

function input(id) {
  return {
    msg: { platform: 'wechat', chatId: 'test', msgId: id, text: 'private-body-' + id },
    decision: { action: 'ignore', reason: 'silent' },
  };
}

test('已有配置为空或损坏时，启动后不留新原文、不启动自动定位，不改写坏文件', async t => {
  const location = require('../src/services/location');
  const factory = location.createLocationService;
  let calls = 0;
  t.mock.method(location, 'createLocationService', () => factory({
    detect: async () => { calls++; return null; },
  }));
  const cases = ['{', '{"log":{"traceRaw":false', '[]', 'null', '', '  \n'];
  for (const [index, contents] of cases.entries()) {
    await t.test('损坏配置 ' + (index + 1), child => {
      const { config, bot, trace } = fixture(child, {}, contents);
      assert.equal(bot.trace.record(input('after-boot')), null);
      assert.equal(fs.existsSync(trace.rawDir), false);
      assert.equal(trace.raw, false);
      assert.equal(config.env.autoDetect, false);
      assert.ok(config.configError);
      assert.equal(fs.readFileSync(config.paths.configFile, 'utf8'), contents);
    });
  }
  assert.equal(calls, 0);
});

function traceText(trace) {
  return fs.readdirSync(trace.dir).filter(name => name.endsWith('.jsonl'))
    .map(name => fs.readFileSync(path.join(trace.dir, name), 'utf8')).join('');
}

test('关闭追踪后，Bot 已持有的记录器立即停止写入判定链和原文', t => {
  const runtime = fixture(t);
  const trace = runtime.bot.trace;
  const record = trace.record;
  const first = record(input('before'));
  const original = traceText(trace);
  const originals = [first.fp + '.json'];
  assert.deepEqual(fs.readdirSync(trace.rawDir), originals);
  assert.ok(original.includes(first.fp));
  applyConfigPatch(runtime, { 'log.trace': false, 'log.traceRaw': false });
  assert.equal(runtime.config.log.trace, false);
  assert.equal(runtime.config.log.traceRaw, false);
  const result = record(input('after'));
  assert.deepEqual(fs.readdirSync(trace.rawDir), originals);
  assert.equal(traceText(trace), original);
  assert.equal(result, null);
  assert.equal(runtime.trace, trace);
  assert.equal(trace.enabled, false);
  assert.equal(trace.raw, false);
});

test('单独关闭原文副本保留脱敏判定链，重新开启只记录新消息', t => {
  const runtime = fixture(t);
  const trace = runtime.bot.trace;
  applyConfigPatch(runtime, { log: { traceRaw: false } });
  const hidden = trace.record(input('hidden'));
  assert.ok(hidden);
  assert.equal(fs.existsSync(trace.rawDir), false);
  assert.equal(trace.enabled, true);
  assert.equal(trace.raw, false);
  assert.ok(traceText(trace).includes(hidden.fp));
  assert.doesNotMatch(traceText(trace), /private-body/);
  assert.throws(() => applyConfigPatch(runtime, { 'log.traceRaw': 'invalid' }), { statusCode: 400 });
  assert.equal(trace.raw, false);
  applyConfigPatch(runtime, { 'log.traceRaw': true });
  const visible = trace.record(input('visible'));
  assert.deepEqual(fs.readdirSync(trace.rawDir), [visible.fp + '.json']);
  assert.equal(trace.raw, true);
});

test('手改文件启停追踪时，不重建 Bot，主开关关闭优先于原文开关', t => {
  const runtime = fixture(t, { trace: false, traceRaw: true });
  const trace = runtime.bot.trace;
  const file = runtime.config.paths.configFile;
  let changed;
  t.mock.method(fs, 'watch', (_dir, callback) => {
    changed = callback;
    return { unref() {}, on() {}, close() {} };
  });
  runtime.config.watchConfig = true;
  watchConfigFile(runtime);
  function edit(enabled) {
    const config = JSON.parse(fs.readFileSync(file, 'utf8'));
    config.log.trace = enabled;
    fs.writeFileSync(file, JSON.stringify(config));
    let reload;
    const timer = t.mock.method(global, 'setTimeout', callback => { reload = callback; return {}; });
    changed('change', path.basename(file));
    timer.mock.restore();
    reload();
  }
  assert.equal(trace.record(input('off')), null);
  assert.equal(fs.existsSync(trace.dir), false);
  edit(true);
  assert.equal(runtime.config.log.trace, true);
  const visible = trace.record(input('on'));
  assert.ok(visible);
  edit(false);
  assert.equal(trace.enabled, false);
  assert.equal(trace.record(input('off-again')), null);
  assert.deepEqual(fs.readdirSync(trace.rawDir), [visible.fp + '.json']);
});
