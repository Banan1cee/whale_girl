'use strict';

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const { createHash, randomUUID } = require('node:crypto');
const { UnifiedPluginRuntime } = require('../src/services/unifiedPluginRuntime');

function setup(t, options) {
  const dataDir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-plugin-v5-'));
  const root = path.join(dataDir, 'plugins');
  fs.mkdirSync(root);
  // 夹具清单默认声明 appEpoch: 2（正式版）；运行时代次必须与夹具一致，
  // 需要验证旧代次行为的用例通过 options 显式覆盖 appEpoch。
  const runtime = new UnifiedPluginRuntime({ dataDir, appEpoch: 2, ...options });
  t.after(async () => {
    await runtime.stop();
    fs.rmSync(dataDir, { recursive: true, force: true });
  });
  const install = (id, javascript, { epoch = randomUUID(), level = 4, fullAccess = level === 4, grantFields = {}, ...overrides } = {}) => {
    const plugin = path.join(root, id);
    fs.mkdirSync(path.join(plugin, 'data'), { recursive: true });
    const manifest = { format: 'whale-plugin/1', level, id, name: 'Fixture', author: 'Tester', version: '1.0.0', minAppVersion: '1.0.0',
      description: 'Fixture plugin', appEpoch: 2,
      runtime: level === 4 ? 'node-full' : 'wasm-restricted', entry: level === 4 ? 'plugin.js' : 'plugin.wasm', provides: { 'tool.run@1': { mode: 'tool', scope: 'manual' } },
      calls: [], ...overrides };
    const raw = JSON.stringify(manifest);
    const digest = value => createHash('sha256').update(value).digest('hex');
    fs.writeFileSync(path.join(plugin, 'plugin.json'), raw);
    fs.writeFileSync(path.join(plugin, manifest.entry), javascript);
    fs.writeFileSync(path.join(plugin, 'grant.json'), JSON.stringify({ epoch,
      packageHash: createHash('sha256').update(raw).update(javascript).digest('hex'),
      manifestHash: digest(raw), entryHash: digest(javascript), enabled: true, level, fullAccess, nodeFullConfirmed: fullAccess, chatConfirmed: level === 3,
      approvedCalls: manifest.calls, approvedProviders: Object.keys(manifest.provides), approvedDataAccess: manifest.dataAccess || [], settings: { level: 2 }, ...grantFields }));
    return plugin;
  };
  return { runtime, root, install };
}

test('restricted level 1 runs an integer tool without Node authorization', async t => {
  const { runtime, install } = setup(t);
  const module = Buffer.from('0061736d010000000105016000017f030201000707010372756e00000a06010400412a0b', 'hex');
  install('integer', module, { level: 1 });
  const [flow] = runtime.installed();
  assert.ok(flow);
  assert.equal(await runtime.invoke(flow, 'tool.run@1', null), 42);
});

// 只用标准 Wasm 与逐字节输出，不依赖本机 WAT 编译器。
function wasmOutput(text, namespace = 'whale_plugin') {
  const section = (id, bytes) => [id, bytes.length, ...bytes];
  const body = [0, ...Array.from(Buffer.from(text)).flatMap(byte => [65, ...(byte < 64 ? [byte] : [(byte & 127) | 128, byte >> 7]), 16, 0]), 65, 0, 11];
  return Buffer.from([0, 97, 115, 109, 1, 0, 0, 0,
    ...section(1, [2, 96, 1, 127, 0, 96, 0, 1, 127]),
    ...section(2, [1, namespace.length, ...Buffer.from(namespace), 11, ...Buffer.from('output_byte'), 0, 0]),
    ...section(3, [1, 1]), ...section(7, [1, 3, 114, 117, 110, 0, 1]), ...section(10, [1, body.length, ...body])]);
}

test('partial grants are valid subsets and only approved data access reaches the plugin', async t => {
  const { runtime, install } = setup(t);
  const provides = {
    'tool.run@1': { mode: 'tool', scope: 'manual' },
    'chat.reply@1': { mode: 'enhance', scope: 'all' },
  };
  install('partial', wasmOutput('{"text":"ok"}'), {
    level: 3,
    provides,
    dataAccess: ['chat.history', 'model.prompt'],
    grantFields: {
      approvedProviders: ['chat.reply@1'],
      approvedCalls: [],
      approvedDataAccess: ['chat.history'],
    },
  });
  const [flow] = runtime.installed();
  assert.ok(flow, 'legal partial grant must load');
  assert.deepEqual(Object.keys(flow.provides), ['chat.reply@1']);
  assert.deepEqual(flow.dataAccess, ['chat.history']);

  let payload;
  t.mock.method(runtime, 'spawn', job => {
    payload = job.payload;
    runtime.finish(job, null, { text: 'ok' });
  });
  await runtime.invoke(flow, 'chat.reply@1', {
    message: { text: 'example' },
    text: 'draft',
    history: [{ role: 'user', text: 'synthetic history' }],
    system: 'synthetic system prompt',
  });
  assert.deepEqual(payload, {
    message: { text: 'example' },
    text: 'draft',
    history: [{ role: 'user', text: 'synthetic history' }],
  });
});

test('grant arrays reject non-arrays, duplicates, unknown names, and disabled calls', t => {
  const { runtime, install } = setup(t);
  const provides = {
    'tool.run@1': { mode: 'tool', scope: 'manual' },
    'chat.reply@1': { mode: 'enhance', scope: 'all' },
  };
  const calls = ['status.read@1', 'message.submit@1'];
  const dataAccess = ['chat.history', 'model.prompt'];
  const valid = {
    approvedProviders: Object.keys(provides),
    approvedCalls: ['status.read@1'],
    approvedDataAccess: dataAccess,
  };
  const matrix = [
    ['provider-not-array', { approvedProviders: 'tool.run@1' }],
    ['provider-duplicate', { approvedProviders: ['tool.run@1', 'tool.run@1'] }],
    ['provider-unknown', { approvedProviders: ['tool.run@1', 'not-declared@1'] }],
    ['call-not-array', { approvedCalls: null }],
    ['call-duplicate', { approvedCalls: ['status.read@1', 'status.read@1'] }],
    ['call-unknown', { approvedCalls: ['status.read@1', 'not-declared@1'] }],
    ['call-disabled', { approvedCalls: ['message.submit@1'] }],
    ['data-not-array', { approvedDataAccess: 'chat.history' }],
    ['data-duplicate', { approvedDataAccess: ['chat.history', 'chat.history'] }],
    ['data-unknown', { approvedDataAccess: ['chat.history', 'not-declared'] }],
  ];
  for (const [id, grant] of matrix) {
    install(id, echo, { provides, calls, dataAccess, grantFields: { ...valid, ...grant } });
  }
  assert.deepEqual(runtime.installed(), []);
});

test('legacy grants may omit approvedDataAccess only when dataAccess was not declared', t => {
  const { runtime, install } = setup(t);
  const chat = { 'chat.reply@1': { mode: 'enhance', scope: 'all' } };
  install('legacy-no-data', echo, { grantFields: { approvedDataAccess: undefined } });
  install('missing-declared-data', echo, {
    provides: chat,
    dataAccess: ['chat.history'],
    grantFields: { approvedDataAccess: undefined },
  });
  assert.deepEqual(runtime.installed().map(flow => flow.id), ['legacy-no-data']);
  assert.deepEqual(runtime.installed()[0].dataAccess, []);
});

test('restricted text and chat providers return their level-specific results', async t => {
  const { runtime, install } = setup(t);
  install('text', wasmOutput('你好'), { level: 2 });
  const provides = { 'chat.reply@1': { mode: 'enhance', scope: 'all' } };
  install('chat', wasmOutput('{"text":"ok"}'), { level: 3, provides });
  install('no-chat-consent', wasmOutput('{"text":"ok"}'), { level: 3, provides, grantFields: { chatConfirmed: false } });
  install('low-chat', wasmOutput('no'), { level: 2, provides });
  install('host-call', wasmOutput('no'), { level: 3, calls: ['status.read@1'] });
  install('full-grant', wasmOutput('no'), { level: 2, fullAccess: true });
  const [chat, text] = runtime.installed();
  assert.deepEqual(runtime.installed().map(flow => flow.id), ['chat', 'text']);
  assert.deepEqual(await runtime.invoke(chat, 'chat.reply@1', {}), { text: 'ok' });
  assert.equal(await runtime.invoke(text, 'tool.run@1', ''), '你好');
});

test('restricted Wasm rejects non-whitelisted imports and stops running after revocation', async t => {
  const { runtime, install } = setup(t);
  install('foreign-import', wasmOutput('x', 'wasi_snapshot_preview1'), { level: 2 });
  const [flow] = runtime.installed();
  await assert.rejects(runtime.invoke(flow, 'tool.run@1', ''), { code: 'plugin_error' });
  fs.unlinkSync(path.join(flow.pluginData, '..', 'grant.json'));
  await assert.rejects(runtime.invoke(flow, 'tool.run@1', ''), { code: 'grant_revoked' });
});

test('level 3 data access must be granted before history or system prompt reach the plugin', async t => {
  const { runtime, install } = setup(t);
  const provides = { 'chat.reply@1': { mode: 'enhance', scope: 'all' } };
  install('granted', wasmOutput('{"text":"ok"}'), { level: 3, provides, dataAccess: ['chat.history'] });
  install('revoked', wasmOutput('{"text":"ok"}'), { level: 3, provides, dataAccess: ['chat.history'],
    grantFields: { approvedDataAccess: [] } });
  install('not-allowed', wasmOutput('{"text":"ok"}'), { level: 2, provides, dataAccess: ['chat.history'] });
  const [granted] = runtime.installed();
  assert.equal(granted.id, 'granted');
  assert.deepEqual(granted.dataAccess, ['chat.history']);
  assert.deepEqual(await runtime.invoke(granted, 'chat.reply@1', { message: {}, text: '' }), { text: 'ok' });
});

test('reply provider input is projected to the target grant before transport', async t => {
  const { runtime, install } = setup(t);
  const provides = { 'chat.reply@1': { mode: 'enhance', scope: 'all' } };
  const grants = { plain: [], history: ['chat.history'], prompt: ['model.prompt'], both: ['chat.history', 'model.prompt'] };
  for (const [id, dataAccess] of Object.entries(grants)) {
    install(id, wasmOutput('{"text":"ok"}'), { level: 3, provides, dataAccess });
  }
  // 记录投影并结束任务，不把测试数据传给插件进程。
  const inputs = new Map();
  t.mock.method(runtime, 'spawn', job => {
    inputs.set(job.flow.id, job.payload);
    runtime.finish(job, null, { text: 'ok' });
  });
  const base = { message: { text: 'example' }, text: 'draft', output: { text: 'previous draft' } };
  const history = [{ role: 'user', text: 'synthetic history' }];
  const system = 'synthetic system prompt';
  for (const flow of runtime.installed()) {
    await runtime.invoke(flow, 'chat.reply@1', { ...base, history, system });
  }
  assert.deepEqual(inputs.get('plain'), base);
  assert.deepEqual(inputs.get('history'), { ...base, history });
  assert.deepEqual(inputs.get('prompt'), { ...base, system });
  assert.deepEqual(inputs.get('both'), { ...base, history, system });
});

test('scheduled manifests require a bounded interval and validate optional entry bytes', t => {
  const { runtime, install } = setup(t);
  const { validateManifest } = require('../src/services/pluginProtocol');
  const source = `exports.providers = { 'task.tick@1': () => null };`;
  const manifest = intervalSeconds => ({ provides: { 'task.tick@1': { mode: 'schedule', scope: 'all', intervalSeconds } } });
  const invalid = install('missing-interval', source, manifest(undefined));
  const valid = install('valid-interval', source, manifest(30));
  const raw = directory => fs.readFileSync(path.join(directory, 'plugin.json'));
  const entryBytes = Buffer.from(source);
  const options = { appVersion: '1.0.0', appEpoch: 2 };
  assert.throws(() => validateManifest(raw(invalid), options), /manifest_provider_interval_invalid/);
  assert.deepEqual(runtime.installed().map(flow => flow.id), ['valid-interval']);
  assert.equal(validateManifest(raw(valid), { ...options, entryBytes }).id, 'valid-interval');
  assert.throws(() => validateManifest(raw(valid), { ...options, entryBytes: Buffer.alloc(0) }), /entry_size_invalid/);
});

const echo = `exports.providers = { 'tool.run@1': input => input };`;

test('large Node entries stay out of the queue and IPC, including UTF-8 split across read boundaries', async t => {
  const { runtime, install } = setup(t);
  const prefix = '/*' + 'A'.repeat(65533) + '鲸' + 'A'.repeat(2 * 1024 * 1024) + '*/';
  install('large', prefix + echo);
  install('truncated', Buffer.concat([Buffer.from(prefix), Buffer.from([0xe9, 0xb2])]));
  const [flow] = runtime.installed();
  assert.equal(flow.id, 'large');
  assert.equal(runtime.read('truncated'), null);
  const send = runtime.send.bind(runtime);
  let initBytes, queuedSource;
  t.mock.method(runtime, 'send', (job, message) => {
    if (message.type === 'init') {
      initBytes = Buffer.byteLength(JSON.stringify(message));
      queuedSource = Object.hasOwn(job.flow, 'source');
    }
    send(job, message);
  });
  assert.equal(await runtime.invoke(flow, 'tool.run@1', '通过'), '通过');
  assert.ok(initBytes < 4096, 'the init message must not serialize the Node source');
  assert.equal(queuedSource, false);
  assert.equal(Object.hasOwn(flow, 'source'), false);
});

test('a Node worker rejects a same-size entry replaced after approval and before compilation', async t => {
  const { runtime, install } = setup(t);
  const marker = "require('node:fs').writeFileSync('executed', '1');";
  const dir = install('swap', ' '.repeat(marker.length) + echo);
  const [flow] = runtime.installed();
  const send = runtime.send.bind(runtime);
  t.mock.method(runtime, 'send', (job, message) => {
    if (message.type === 'init') fs.writeFileSync(path.join(dir, 'plugin.js'), marker + echo);
    send(job, message);
  });
  await assert.rejects(runtime.invoke(flow, 'tool.run@1', {}), { code: 'grant_revoked' });
  assert.equal(fs.existsSync(path.join(dir, 'data', 'executed')), false);
});

test('approval rechecks the bytes of same-size Node entries even when the timestamp is restored', t => {
  const { runtime, install } = setup(t);
  const file = path.join(install('change', echo), 'plugin.js');
  const stamp = new Date(1700000000000);
  fs.utimesSync(file, stamp, stamp);
  const [flow] = runtime.installed();
  fs.writeFileSync(file, echo.replace('=> input', '=> false'));
  fs.utimesSync(file, stamp, stamp);
  assert.equal(runtime.isApproved(flow), false);
});

test('only granted whale-plugin/1 directories load; providers run in the plugin data directory', async t => {
  const { runtime, root, install } = setup(t);
  fs.writeFileSync(path.join(root, 'flat.flow.json'), JSON.stringify({ api: 5 }));
  install('old', echo, { format: 'whale-plugin/0' });
  install('old-fields', echo, { api: 5, hooks: ['tool.run@1'] });
  install('no-epoch', echo, { epoch: null });
  install('no-consent', echo, { fullAccess: false });
  const modified = install('tampered', echo);
  fs.appendFileSync(path.join(modified, 'plugin.js'), '\n// Changed after consent');
  install('tool', `exports.providers = { 'tool.run@1': input => ({ ...input, cwd: process.cwd() }) };`);
  assert.deepEqual(runtime.installed().map(flow => flow.id), ['tool']);
  const [flow] = runtime.installed();
  assert.equal(runtime.isApproved(flow), true);
  assert.deepEqual(await runtime.invoke(flow, 'tool.run@1', { number: 42 }), { number: 42, cwd: path.join(root, 'tool', 'data') });
  await assert.rejects(runtime.invoke(flow, 'chat.reply@1', {}), { code: 'capability_not_declared' });
});

test('the Worker only runs versioned providers and permits declared host calls', async t => {
  const seen = [];
  const { runtime, install } = setup(t, { hostCall: async (name, input, flow, { signal, deadline }) => {
    seen.push({ name, input, id: flow.id, aborted: signal.aborted, deadline });
    return { state: 'ready' };
  } });
  const source = `exports.providers = { 'tool.run@1': async (input, { host }) => {
    try { return await host.call('status.read@1', input); } catch (error) { return {code: error.code}; }
  } };`;
  install('allowed', source, { calls: ['status.read@1'] });
  install('blocked', source);
  install('legacy-entry', `exports.run = () => 'must not execute';`);
  const [allowed, blocked, legacy] = runtime.installed();
  const deadline = Date.now() + 5000;
  assert.deepEqual(await runtime.invoke(allowed, 'tool.run@1', { probe: true }, { deadline }), { state: 'ready' });
  assert.deepEqual(await runtime.invoke(blocked, 'tool.run@1', {}), { code: 'host_capability_not_declared' });
  await assert.rejects(runtime.invoke(legacy, 'tool.run@1', {}), { code: 'plugin_error' });
  assert.deepEqual(seen, [{ name: 'status.read@1', input: { probe: true }, id: 'allowed', aborted: false, deadline }]);
});

test('a declared capability still requires its grant, and the handler sees fresh settings and a signal', async t => {
  const { runtime, install } = setup(t, { hostCall: () => assert.fail('unapproved RPC reached the host') });
  install('tool', `exports.providers = { 'tool.run@1': async (_input, { host, signal, settings }) => {
    try { await host.call('status.read@1', {}); }
    catch (error) { return { code: error.code, aborted: signal.aborted, level: settings.level }; }
  } };`, { calls: ['status.read@1'], grantFields: { approvedCalls: [] } });
  const [flow] = runtime.installed();
  assert.deepEqual(await runtime.invoke(flow, 'tool.run@1', {}), {
    code: 'host_capability_not_declared', aborted: false, level: 2,
  });
  install('tool', echo, { grantFields: { approvedProviders: [] } });
  await assert.rejects(runtime.invoke(runtime.installed()[0], 'tool.run@1', {}), { code: 'capability_not_declared' });
});

test('globally disabled calls do not prevent installation or reach the host even if listed in the grant', async t => {
  let called = false;
  const { runtime, install } = setup(t, { hostCall: () => { called = true; } });
  install('tool', `exports.providers = { 'tool.run@1': async (_input, { host }) => {
    try { await host.call('message.submit@1', {}); } catch (error) { return error.code; }
    return 'unexpected success';
  } };`, { calls: ['status.read@1', 'message.submit@1'], grantFields: { approvedCalls: ['status.read@1'] } });
  const [flow] = runtime.installed();
  assert.deepEqual(flow.calls, ['status.read@1']);
  assert.equal(await runtime.invoke(flow, 'tool.run@1', {}), 'host_capability_disabled');
  assert.equal(called, false);
  install('forged', echo, { calls: ['message.submit@1'] });
  assert.deepEqual(runtime.installed().map(item => item.id), ['tool']);
});

test('manifest version ranges, UTF-8 entry, and saved settings must validate before registration', t => {
  const { runtime, install } = setup(t);
  const settingsSchema = { type: 'object', properties: { level: { type: 'integer', minimum: 1 } },
    required: ['level'], additionalProperties: false };
  const appCompatibility = [{ appEpoch: 1, minAppVersion: '4.1.2' }, { appEpoch: 2, minAppVersion: '1.0.0' }];
  install('valid', echo, { appCompatibility, maxAppVersion: '1.0.9', settingsSchema });
  install('missing-field', echo, { description: undefined });
  install('bad-epoch', echo, { appEpoch: 3 });
  install('duplicate-epoch', echo, { appCompatibility: [appCompatibility[0], appCompatibility[0]] });
  install('range-backwards', echo, { appCompatibility: [{ ...appCompatibility[1], maxAppVersion: '0.9.9' }] });
  install('top-backwards', echo, { maxAppVersion: '1.0' });
  install('bad-version', echo, { version: 'v1.0.0' });
  install('bad-settings', echo, { settingsSchema, grantFields: { settings: { level: '2' } } });
  install('bad-utf8', Buffer.from([0xc3, 0x28]));
  assert.deepEqual(runtime.installed().map(flow => flow.id), ['valid']);
});

test('runtime read() enforces the current appVersion and appEpoch like validateManifest', t => {
  const { validateManifest } = require('../src/services/pluginProtocol');
  const { runtime, root, install } = setup(t, { appVersion: '4.9.0', appEpoch: 1 });
  const base = { appEpoch: 1, minAppVersion: '4.1.5' };
  install('baseline', echo, base);
  install('min-too-high', echo, { ...base, minAppVersion: '99.0.0' });
  install('max-too-low', echo, { ...base, maxAppVersion: '4.2.0' });
  install('epoch-two-only', echo, { ...base, appCompatibility: [{ appEpoch: 2, minAppVersion: '1.0.0' }] });
  install('epoch-one-range-miss', echo, {
    ...base, appCompatibility: [{ appEpoch: 1, minAppVersion: '4.1.5', maxAppVersion: '4.2.0' }],
  });
  install('range-hit', echo, {
    ...base, appCompatibility: [{ appEpoch: 1, minAppVersion: '4.8.0', maxAppVersion: '4.9.0' }],
  });
  assert.deepEqual(runtime.installed().map(flow => flow.id), ['baseline', 'range-hit']);
  const check = id => validateManifest(fs.readFileSync(path.join(root, id, 'plugin.json')),
    { appVersion: '4.9.0', appEpoch: 1 });
  for (const id of ['baseline', 'range-hit']) assert.equal(check(id).id, id);
  for (const id of ['min-too-high', 'max-too-low', 'epoch-two-only', 'epoch-one-range-miss']) {
    assert.equal(runtime.read(id), null, `${id} must be rejected by runtime read()`);
    assert.throws(() => check(id), /app_version_incompatible/);
  }

  // 第二个运行时显式切到 epoch 2：只声明 epoch 2 的清单应被接受，旧代次清单被拒绝。
  const newer = setup(t, { appVersion: '4.9.0', appEpoch: 2 });
  newer.install('epoch-two-only', echo, {
    appEpoch: 2, minAppVersion: '1.0.0', appCompatibility: [{ appEpoch: 2, minAppVersion: '1.0.0' }],
  });
  newer.install('epoch-one-default', echo, { appEpoch: 1, minAppVersion: '4.1.5' });
  assert.deepEqual(newer.runtime.installed().map(flow => flow.id), ['epoch-two-only']);

  const defaults = new UnifiedPluginRuntime({ dataDir: path.join(os.tmpdir(), 'whale-plugin-defaults-unused') });
  assert.equal(defaults.appVersion, require('../package.json').version);
  assert.equal(defaults.appEpoch, 1);
});

test('changing settings invalidates the old revision even without rotating the epoch', async t => {
  const { runtime, install } = setup(t);
  const epoch = randomUUID();
  const source = `exports.providers = { 'tool.run@1': (_input, { settings }) => settings.level };`;
  install('tool', source, { epoch });
  const [old] = runtime.installed();
  install('tool', source, { epoch, grantFields: { settings: { level: 3 } } });
  assert.equal(runtime.isApproved(old), false);
  await assert.rejects(runtime.invoke(old, 'tool.run@1', {}), { code: 'grant_revoked' });
  assert.equal(await runtime.invoke(runtime.installed()[0], 'tool.run@1', {}), 3);
});

test('a new epoch revokes queued and active work, aborts the matching host call, and drops its late result', async t => {
  let enter;
  const entered = new Promise(resolve => { enter = resolve; });
  let finish;
  const { runtime, install } = setup(t, { hostCall: async (_name, _input, _flow, { signal }) => {
    enter(signal);
    return new Promise(resolve => { finish = resolve; });
  } });
  const source = `exports.providers = { 'tool.run@1': async (input, { host }) => {
    if (input.hold) return host.call('status.read@1');
    return 'new generation';
  } };`;
  install('tool', source, { calls: ['status.read@1'] });
  const [flow] = runtime.installed();
  const active = assert.rejects(runtime.invoke(flow, 'tool.run@1', { hold: true }), { code: 'grant_revoked' });
  const queued = assert.rejects(runtime.invoke(flow, 'tool.run@1', {}), { code: 'grant_revoked' });
  const rpcSignal = await entered;
  install('tool', source, { calls: ['status.read@1'] });
  runtime.reconcile();
  await Promise.all([active, queued]);
  assert.equal(rpcSignal.aborted, true);
  finish({ ignored: true });
  assert.equal(runtime.isApproved(flow), false);
  assert.equal(await runtime.invoke(runtime.installed()[0], 'tool.run@1', {}), 'new generation');
});

test('deadline includes queue time and an active timeout retires a busy Worker', async t => {
  let enter;
  const entered = new Promise(resolve => { enter = resolve; });
  const { runtime, install } = setup(t, { hostCall: async () => { enter(); return null; } });
  install('tool', `exports.providers = { 'tool.run@1': async (input, { host }) => {
    if (input === 'hold') { await host.call('status.read@1'); for (;;) {} }
    return input;
  } };`, { calls: ['status.read@1'] });
  const [flow] = runtime.installed();
  const controller = new AbortController();
  const deadline = Date.now() + 1600;
  const active = assert.rejects(runtime.invoke(flow, 'tool.run@1', 'hold', { deadline }), { code: 'capability_timeout' });
  await entered;
  const cancelled = assert.rejects(runtime.invoke(flow, 'tool.run@1', 'queued', { signal: controller.signal }),
    { code: 'capability_aborted' });
  controller.abort();
  await cancelled;
  await assert.rejects(runtime.invoke(flow, 'tool.run@1', 'queued', { deadline: Date.now() + 50 }),
    { code: 'capability_timeout' });
  await active;
  assert.equal(await runtime.invoke(flow, 'tool.run@1', 'ok'), 'ok');
});

test('插件只收到公开业务错误码，未知异常不透传路径或正文', async t => {
  const { runtime, install } = setup(t);
  const { PluginHost } = require('../src/services/pluginHost');
  const host = new PluginHost({ config: {}, plugins: runtime });
  runtime.hostCall = (name, ...args) => {
    if (name === 'status.read@1') throw Object.assign(new Error('private path'), { code: 'private detail' });
    return host.call(name, ...args);
  };
  install('errors', `exports.providers = { 'tool.run@1': async (_, {host}) => {
    const responses = [];
    for (const [name, input] of [
      ['message.sendImage@1', {chatId:'peer', url:'http://localhost/a'}],
      ['message.sendCover@1', {chatId:'peer', coverId:'clip'}],
      ['message.send@1', {}],
      ['wechat.status@1', {}],
      ['settings.write@1', { provider: 'fixture' }],
      ['status.read@1', {}],
    ]) {
      try { await host.call(name, input); }
      catch (e) { responses.push([e.code, e.message]); }
    }
    return responses;
  } };`, { calls: ['message.sendImage@1', 'message.sendCover@1', 'message.send@1', 'wechat.status@1', 'settings.write@1', 'status.read@1'] });
  const [flow] = runtime.installed();
  const codes = ['invalid_image_url', 'cover_root_invalid', 'invalid_host_capability_input',
    'wechat_gateway_unavailable', 'plugin_connection_settings_forbidden', 'host_call_failed'];
  assert.deepEqual(await runtime.invoke(flow, 'tool.run@1', {}), codes.map(code => [code, code]));
});

test('四级工作进程从自身数据目录发送音频，另一个插件不能读回执，撤权不再领取', async t => {
  const { PluginHost } = require('../src/services/pluginHost');
  const { ReminderService } = require('../src/services/reminderService');
  const { isPluginTaskAuthorized } = require('../src/services/pluginTaskAuthorization');
  const { runtime, install, root } = setup(t);
  const config = { paths: { dataDir: path.dirname(root) }, reminder: { enabled: true } };
  const reminders = new ReminderService(config);
  reminders.pluginAllowed = (task, call) => isPluginTaskAuthorized(runtime, task, call);
  const host = new PluginHost({ config, reminders, plugins: runtime });
  runtime.hostCall = (...args) => host.call(...args);
  const source = `exports.providers = { 'tool.run@1': async (input, {host}) => {
    if (input.id) return host.call('message.status@1', input);
    return host.call('message.sendAudio@1', { chatId:'peer', file:'tone.wav' });
  } };`;
  const calls = ['message.sendAudio@1', 'message.status@1'];
  const dir = install('audio-owner', source, { calls });
  install('audio-reader', source, { calls });
  const header = Buffer.from('52494646a43e000057415645666d74201000000001000100401f0000803e00000200100064617461803e0000', 'hex');
  fs.writeFileSync(path.join(dir, 'data', 'tone.wav'), Buffer.concat([header, Buffer.alloc(16000)]));
  const [owner, reader] = runtime.installed();
  const { id, status } = await runtime.invoke(owner, 'tool.run@1', {});
  assert.equal(status, 'queued');
  assert.equal((await runtime.invoke(reader, 'tool.run@1', { id })).status, 'unknown');
  assert.equal((await runtime.invoke(owner, 'tool.run@1', { id })).status, 'queued');
  fs.unlinkSync(path.join(dir, 'grant.json'));
  assert.deepEqual(reminders.due(), []);
  assert.deepEqual(fs.readdirSync(path.join(config.paths.dataDir, 'plugin-audio-outbox')), []);
});
