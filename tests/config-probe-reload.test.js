'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const vm = require('node:vm');
const { EventEmitter } = require('node:events');
const { loadConfig } = require('../src/infra/config');
const { applyConfigPatch, watchConfigFile } = require('../src/infra/configPatch');
const features = require('../src/infra/features');

// 保留真实的定时、异步探测、缓存和重载逻辑，系统定位与网络全部替换成受控输入。
function fixture(t, { manual = '', automatic = true, offline = false, pause = '' } = {}) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-reload-probe-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true, maxRetries: 3 }));
  const file = path.join(root, 'config.json');
  fs.writeFileSync(file, JSON.stringify({ env: { autoDetect: automatic, location: manual } }));
  const config = loadConfig({ root, env: {} });
  const timers = new Set(), pending = [], calls = [];
  let resume, endResponse;
  const reply = (stage, result) => {
    calls.push(stage);
    if (stage !== pause) return result;
    return new Promise(resolve => { resume = () => resolve(result); });
  };
  let now = 100000;
  const context = {
    module: { exports: {} }, process: { platform: 'win32' }, Date: { now: () => now }, Buffer, URL,
    setInterval(tick) { timers.add(tick); return tick; },
    clearInterval(tick) { assert.ok(timers.delete(tick)); },
    require(id) {
      if (id === '../infra/features') return features;
      if (id === 'node:child_process') return {
        execFile(_bin, _args, _options, done) { pending.push(done); },
      };
      if (id === '../adapters/websearch') return {
        ipCity() { return reply('ip', 'mock'); },
        geocodeCity() { return reply('city', { name: '测试城市' }); },
      };
      if (id === 'node:https' || id === 'node:http') {
        return { get(_url, _options, done) {
          calls.push('reverse');
          const req = Object.assign(new EventEmitter(), { destroy() {} });
          if (pause === 'aborted' || pause === 'timeout') {
            const res = Object.assign(new EventEmitter(), { statusCode: 200, headers: {} });
            done(res);
            resume = () => pause === 'aborted' ? res.emit('aborted') : req.emit('timeout');
            endResponse = () => res.emit('end');
            return req;
          }
          const redirect = Object.assign(new EventEmitter(), { statusCode: 307, headers: { location: '/again' }, resume() {} });
          if (calls.length === 1) resume = () => done(redirect);
          else done(Object.assign(redirect, { statusCode: 403 }));
          return req;
        } };
      }
      throw new Error('unexpected dependency: ' + id);
    },
  };
  vm.runInNewContext(fs.readFileSync(require.resolve('../src/services/location'), 'utf8'), context);
  const probe = context.module.exports.createLocationService();
  t.mock.method(probe, 'startAutoProbe');
  const runtime = { config, locationProbe: probe, logger: { info() {}, warn() {} }, offlineConfiguration: offline };
  if (!offline) runtime.stopLocationProbe = probe.startAutoProbe(config);
  t.after(async () => {
    runtime.stopConfigWatch?.();
    const stopping = probe.stop();
    endResponse?.();
    for (const done of pending.splice(0)) done(null, '');
    await stopping;
    assert.equal(timers.size, 0);
  });
  return {
    patch: patch => applyConfigPatch(runtime, patch),
    advance: () => { now += 61000; },
    resume: () => resume(),
    async finish(result = '') {
      await Promise.resolve();
      assert.ok(pending.length > 0, 'expected a synthetic location request');
      pending.shift()(null, result);
      await new Promise(resolve => setImmediate(resolve));
    },
    config, runtime, probe, timers, pending, calls, file,
  };
}

test('修改日志、时区或同值开关不重置计时器，不打断正在进行的探测', async t => {
  const f = fixture(t);
  const [tick] = f.timers;
  await Promise.resolve();
  assert.equal(f.pending.length, 1);
  f.patch({ 'log.level': 'warn' });
  f.patch({ 'env.timezone': 'UTC', 'env.autoDetect': true });
  let change, debounce;
  t.mock.method(fs, 'watch', (_dir, fn) => { change = fn; return { close() {} }; });
  t.mock.method(global, 'setTimeout', fn => { debounce = fn; return {}; });
  watchConfigFile(f.runtime);
  fs.writeFileSync(f.file, JSON.stringify({ log: { level: 'debug' }, env: { autoDetect: true } }));
  change('change', 'config.json'); debounce();
  assert.equal(f.config.log.level, 'debug');
  assert.deepEqual([...f.timers], [tick]);
  assert.equal(f.pending.length, 1);
  await f.finish();
  assert.equal(f.probe.cached().text, '测试城市');
});

test('手填地点仅在实际值变化时重建任务，联动两个开关时只保留一个定时器', async t => {
  const f = fixture(t, { manual: '测试甲' });
  const [first] = f.timers;
  f.patch({ 'env.location': ' 测试甲 ' });
  assert.deepEqual([...f.timers], [first]);
  f.patch({ 'env.location': '测试乙' });
  assert.equal(f.timers.size, 1);
  assert.ok(!f.timers.has(first));
  assert.equal(f.pending.length, 0);
  f.patch({ 'env.location': '' });
  await Promise.resolve();
  assert.equal(f.pending.length, 1);
  f.patch({ 'features.envContext': false });
  assert.equal(f.timers.size, 0);
  f.patch({ 'env.autoDetect': false });
  f.patch({ 'features.envContext': true });
  assert.equal(f.timers.size, 0);
  f.patch({ 'env.autoDetect': true });
  assert.equal(f.timers.size, 1);
  f.patch({ 'env.autoDetect': false });
  assert.equal(f.timers.size, 0);
});

test('关闭后旧请求不能发起逆地理或 IP 兜底，过期停止句柄也不能关闭新任务', async t => {
  const f = fixture(t);
  await Promise.resolve();
  const oldStop = f.runtime.stopLocationProbe;
  const [oldTick] = f.timers;
  f.patch({ 'env.autoDetect': false });
  f.advance();
  f.patch({ 'env.autoDetect': true });
  await Promise.resolve();
  const [newTick] = f.timers;
  oldStop();
  assert.deepEqual([...f.timers], [newTick]);
  assert.equal(f.pending.length, 2);
  await f.finish('OK|12|34|1000');
  assert.deepEqual(f.calls, []);
  assert.equal(f.probe.cached(), null);
  f.advance();
  oldTick();
  newTick();
  await Promise.resolve();
  assert.equal(f.pending.length, 1);
  await f.finish();
  assert.equal(f.probe.cached().text, '测试城市');
  assert.deepEqual(f.calls, ['ip', 'city']);
});

test('手填地点后忽略旧任务的定位结果，显式刷新仍可用', async t => {
  const f = fixture(t);
  await Promise.resolve();
  f.patch({ 'env.location': '测试地点' });
  await f.finish();
  assert.deepEqual(f.calls, []);
  assert.equal(f.probe.cached(), null);
  const manual = f.probe.refresh({ force: true });
  f.patch({ 'env.autoDetect': false });
  await f.finish();
  assert.equal((await manual).text, '测试城市');
});

for (const pause of ['reverse', 'ip', 'city']) {
  test('在 ' + pause + ' 请求途中关掉环境开关，不跟重定向、不再追查也不写缓存', async t => {
    const f = fixture(t, { pause });
    await f.finish(pause === 'reverse' ? 'OK|12|34|1000' : '');
    const calls = [...f.calls];
    assert.equal(calls.at(-1), pause);
    f.patch({ 'features.envContext': false });
    f.resume();
    await new Promise(resolve => setImmediate(resolve));
    assert.deepEqual(f.calls, calls);
    assert.equal(f.probe.cached(), null);
  });
}

test('插件暂时关闭环境信息时不触发定位，解除后恢复', async t => {
  const f = fixture(t, { automatic: false });
  const plugin = { id: 'test' };
  features.disable(f.config, 'envContext', plugin, () => true);
  f.patch({ 'env.autoDetect': true });
  f.probe.ensureProbe();
  await Promise.resolve();
  assert.equal(f.pending.length, 0);
  features.release(f.config, 'envContext', plugin);
  f.probe.ensureProbe();
  await Promise.resolve();
  assert.equal(f.pending.length, 1);
});

for (const pause of ['aborted', 'timeout']) {
  test('逆地理请求收到响应头后发生 ' + pause + '，内核停止仍能完成', async t => {
    const f = fixture(t, { pause });
    await f.finish('OK|12|34|1000');
    assert.deepEqual(f.calls, ['reverse']);
    let settled = false;
    const stopping = f.runtime.stopLocationProbe();
    stopping.then(() => { settled = true; });
    f.resume();
    await new Promise(resolve => setImmediate(resolve));
    assert.equal(settled, true);
    assert.deepEqual(f.calls, ['reverse']);
    assert.equal(f.probe.cached(), null);
  });
}

test('离线编辑定位设置不启动任何任务', t => {
  const f = fixture(t, { automatic: false, offline: true });
  f.patch({ 'env.autoDetect': true });
  f.patch({ 'env.location': '测试地点' });
  assert.equal(f.pending.length, 0);
  assert.equal(f.timers.size, 0);
  assert.equal(f.probe.startAutoProbe.mock.calls.length, 0);
});

test('热重载快速启停不绕过最短间隔，尚未发起的旧探测也会取消', async t => {
  const f = fixture(t);
  const obsolete = f.runtime.stopLocationProbe;
  for (let i = 0; i < 8; i++) {
    f.patch({ 'env.autoDetect': false });
    f.patch({ 'env.autoDetect': true });
    await Promise.resolve();
    assert.equal(f.timers.size, 1);
  }
  assert.equal(f.pending.length, 0);
  await obsolete();
  f.advance();
  f.probe.ensureProbe();
  await Promise.resolve();
  assert.equal(f.pending.length, 1);
});

test('两个内核独立探测，旧任务收尾不影响另一内核的缓存和停止', async t => {
  const a = fixture(t);
  const b = fixture(t);
  await Promise.resolve();
  assert.notEqual(a.probe, b.probe);
  const stopOld = a.runtime.stopLocationProbe;
  a.patch({ 'env.autoDetect': false });
  let settled = false;
  const stopping = a.runtime.stopLocationProbe();
  assert.strictEqual(stopping, a.runtime.stopLocationProbe());
  stopping.then(() => { settled = true; });
  await b.finish();
  assert.equal(b.probe.cached().text, '测试城市');
  assert.equal(b.timers.size, 1);
  assert.equal(settled, false);
  await a.finish();
  assert.deepEqual(a.calls, []);
  await stopping;
  await stopOld();
  assert.equal(a.probe.cached(), null);
  assert.equal(settled, true);
  assert.equal(b.timers.size, 1);
  assert.equal(b.probe.cached().text, '测试城市');
});
