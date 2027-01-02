'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { setTimeout: delay } = require('node:timers/promises');
const { PluginProcessManager, pluginEnvironment } = require('../src/services/pluginProcessManager');
function fixture(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-managed-process-'));
  const plugin = { id: 'test', packageHash: 'a'.repeat(64), epoch: 'epoch', authRevision: 'revision',
    calls: ['process.start@1', 'process.status@1', 'process.cancel@1'], pluginData: dir };
  let approved = true;
  const manager = new PluginProcessManager({ current: flow => approved && flow.id === plugin.id
    && flow.authRevision === plugin.authRevision ? plugin : null });
  t.after(async () => {
    await manager.stop();
    fs.rmSync(dir, { recursive: true, force: true, maxRetries: 5, retryDelay: 60 });
  });
  const start = (script, extra = {}) => manager.start({ command: process.execPath, args: ['-e', script],
    requestKey: 'fixture', timeoutMs: 2000, ...extra }, plugin);
  return { manager, plugin, dir, start, revoke: () => { approved = false; manager.reconcile(); } };
}
async function until(fn) {
  for (let i = 0; i < 100; i++) { if (fn()) return; await delay(30); }
  assert.ok(fn(), 'bounded wait expired');
}
test('host owns the child after invocation; idempotency prevents duplicate launches', async t => {
  const f = fixture(t);
  const script = "setTimeout(()=>require('node:fs').writeFileSync('completed','yes'),200)";
  const first = await f.start(script);
  assert.equal(first.status, 'running');
  const duplicate = await f.start(script);
  assert.equal(duplicate.taskId, first.taskId);
  await until(() => f.manager.status(first, f.plugin).status === 'completed');
  assert.equal(fs.readFileSync(path.join(f.dir, 'completed'), 'utf8'), 'yes');
  assert.equal((await f.start(script)).status, 'completed');
  await assert.rejects(f.start('console.log(1)'), { code: 'plugin_process_key_conflict' });
});
test('revocation kills the owned process tree and does not complete later', async t => {
  const f = fixture(t);
  const task = await f.start("setTimeout(()=>require('node:fs').writeFileSync('forbidden','yes'),1500)");
  f.revoke();
  await until(() => f.manager.status(task, f.plugin).status === 'cancelled');
  assert.equal(f.manager.status(task, f.plugin).reason, 'grant_revoked');
  assert.equal(fs.existsSync(path.join(f.dir, 'forbidden')), false);
  await assert.rejects(f.start(''), { code: 'grant_revoked' });
});
test('ownership, concurrent quota, cancellation, timeout and shutdown are enforced', async t => {
  const f = fixture(t);
  const task = await f.start('setTimeout(()=>{},10000)');
  assert.throws(() => f.manager.status(task, { ...f.plugin, id: 'other' }), { code: 'plugin_process_forbidden' });
  const second = await f.start('setTimeout(()=>{},10000)', { requestKey: 'second' });
  await assert.rejects(f.start('', { requestKey: 'third' }), { code: 'plugin_process_limit' });
  assert.equal((await f.manager.cancel(task, f.plugin)).status, 'cancelled');
  const timed = await f.start('setTimeout(()=>{},10000)', { requestKey: 'timed', timeoutMs: 100 });
  await until(() => f.manager.status(timed, f.plugin).status === 'cancelled');
  assert.equal(f.manager.status(timed, f.plugin).reason, 'timeout');
  await f.manager.stop();
  assert.equal(f.manager.status(second, f.plugin).reason, 'host_stopped');
});
test('spawn failure is explicit; command never uses a shell; inherited environment excludes secrets', async t => {
  const f = fixture(t);
  await assert.rejects(f.manager.start({command:path.join(f.dir,'missing.exe'),args:[],requestKey:'missing'}, f.plugin), {code:'plugin_process_spawn_failed'});
  process.env.WHALE_PROCESS_TEST_SECRET = 'do-not-inherit';
  t.after(() => { delete process.env.WHALE_PROCESS_TEST_SECRET; });
  const env = pluginEnvironment();
  assert.equal(env.WHALE_PROCESS_TEST_SECRET, undefined);
  assert.equal(env.USERPROFILE, process.env.USERPROFILE);
  await assert.rejects(f.start('', { command: 'node' }), { code:'invalid_host_capability_input' });
  await assert.rejects(f.start('', { env: { KEY: 42 } }), { code:'invalid_host_capability_input' });
});

test('日志允许双点前缀文件名并创建数据目录内的子目录', async t => {
  const f = fixture(t);
  for (const logFile of ['..report.log', 'logs/nested/out.log']) {
    const job = await f.start("process.stdout.write('ok')", { requestKey: logFile, logFile });
    await until(() => f.manager.status(job, f.plugin).status === 'completed');
    assert.equal(fs.readFileSync(path.join(f.dir, logFile), 'utf8'), 'ok');
  }
});

test('日志拒绝越界、普通文件父级以及链接目录', async t => {
  const f = fixture(t);
  fs.writeFileSync(path.join(f.dir, 'not-dir'), '');
  for (const logFile of ['../outside.log', 'not-dir/test.log', '.']) {
    await assert.rejects(f.start('', { requestKey: logFile, logFile }), { code: 'invalid_host_capability_input' });
  }
  const outside = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-other-log-'));
  t.after(() => fs.rmSync(outside, { recursive: true, force: true }));
  fs.symlinkSync(outside, path.join(f.dir, 'alias'), process.platform === 'win32' ? 'junction' : 'dir');
  await assert.rejects(f.start('', { logFile: 'alias/new/log.txt' }), { code: 'invalid_host_capability_input' });
  assert.deepEqual(fs.readdirSync(outside), []);
});

test('相对命令和工作目录从插件数据目录解析，不依赖宿主 cwd 或 PATH', async t => {
  const f = fixture(t);
  fs.mkdirSync(path.join(f.dir, 'bin'));
  fs.mkdirSync(path.join(f.dir, 'work'));
  const name = process.platform === 'win32' ? 'tool.exe' : 'tool';
  fs.copyFileSync(process.execPath, path.join(f.dir, 'bin', name));
  const job = await f.start("require('node:fs').writeFileSync('ok','ok')",
    { command: 'bin/' + name, cwd: 'work' });
  await until(() => f.manager.status(job, f.plugin).status === 'completed');
  assert.equal(fs.readFileSync(path.join(f.dir, 'work', 'ok'), 'utf8'), 'ok');
  for (const extra of [{ command: '../tool' }, { cwd: '../' }]) {
    await assert.rejects(f.start('', { ...extra, requestKey: 'bad' }), { code: 'invalid_host_capability_input' });
  }
});
