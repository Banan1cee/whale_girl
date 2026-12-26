'use strict';

// 使用真实插件 Worker、宿主能力和队列。完成标记代替外部执行器，不连接微信。
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { createHash, randomUUID } = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { UnifiedPluginRuntime } = require('../src/services/unifiedPluginRuntime');
const { PluginHost } = require('../src/services/pluginHost');
const { isPluginTaskAuthorized } = require('../src/services/pluginTaskAuthorization');
const { ReminderService } = require('../src/services/reminderService');

const source = `
const fs = require('node:fs');
const load = () => fs.existsSync('job.json') ? JSON.parse(fs.readFileSync('job.json', 'utf8')) : {};
const save = job => fs.writeFileSync('job.json', JSON.stringify(job));
const send = (host, job, text) => host.call('message.send@1', { chatId: job.chatId, chatType: job.chatType, text });

exports.providers = {
  'chat.pre_reply@1': async ({ message }, { host }) => {
    const { chatId, chatType, senderId, text } = message;
    const job = load();
    if (text === 'begin' && (!job.phase || job.phase === 'declined')) {
      const pending = { chatId, chatType, senderId, phase: 'awaiting' };
      save(pending);
      await send(host, pending, 'confirm?');
      return { action: 'skip' };
    }
    if (job.phase !== 'awaiting' || chatId !== job.chatId || chatType !== job.chatType
        || senderId !== job.senderId || !['accept', 'decline'].includes(text)) return { action: 'pass' };
    save({ ...job, phase: text === 'accept' ? 'working' : 'declined' });
    return { action: 'skip' };
  },
  'task.tick@1': async (_, { host }) => {
    const job = load();
    if (job.phase === 'submitted') return host.call('message.status@1', { id: job.receipt });
    if (job.phase !== 'working' || !fs.existsSync('result.ready')) return { phase: job.phase };
    // 先留下提交中的状态。已入队但应答丢失时，重启也不能盲发第二遍。
    save({ ...job, phase: 'submitting' });
    const receipt = await send(host, job, 'synthetic result');
    save({ ...job, phase: 'submitted', receipt: receipt.id });
    return receipt;
  }
};`;

function fixture(t) {
  const dataDir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-background-'));
  const id = 'fake-background';
  const plugin = path.join(dataDir, 'plugins', id);
  const data = path.join(plugin, 'data');
  fs.mkdirSync(data, { recursive: true });
  const manifest = {
    format: 'whale-plugin/1', level: 4, id, name: 'Fixture', author: 'Fixture',
    version: '1.0.0', minAppVersion: '4.3.0', appEpoch: 1, description: 'Offline task fixture',
    entry: 'plugin.js', runtime: 'node-full',
    provides: {
      'chat.pre_reply@1': { mode: 'gate', scope: 'all' },
      'task.tick@1': { mode: 'schedule', scope: 'all', intervalSeconds: 2 },
    },
    calls: ['message.send@1', 'message.status@1'],
  };
  const raw = JSON.stringify(manifest);
  const hash = text => createHash('sha256').update(text).digest('hex');
  const grant = {
    enabled: true, epoch: randomUUID(), level: 4, fullAccess: true, nodeFullConfirmed: true,
    chatConfirmed: false, packageHash: hash(raw + source), manifestHash: hash(raw), entryHash: hash(source),
    approvedProviders: Object.keys(manifest.provides), approvedCalls: manifest.calls, approvedDataAccess: [], settings: {},
  };
  const writeGrant = enabled => fs.writeFileSync(path.join(plugin, 'grant.json'), JSON.stringify({ ...grant, enabled }));
  fs.writeFileSync(path.join(plugin, 'plugin.json'), raw);
  fs.writeFileSync(path.join(plugin, manifest.entry), source);
  writeGrant(true);

  const config = { paths: { dataDir }, reminder: { enabled: true, maxPerDay: 0 } };
  const reminders = new ReminderService(config);
  let runtime, flow;
  function boot() {
    runtime = new UnifiedPluginRuntime({ dataDir });
    reminders.pluginAllowed = (item, name) => isPluginTaskAuthorized(runtime, item, name);
    const host = new PluginHost({ config, plugins: runtime, reminders });
    runtime.hostCall = (...args) => host.call(...args);
    [flow] = runtime.installed();
    assert.equal(flow?.id, id);
  }
  t.after(async () => {
    await runtime?.stop();
    fs.rmSync(dataDir, { recursive: true, force: true, maxRetries: 5 });
  });
  boot();
  return {
    reminders,
    async gate(chatId, senderId, text, chatType = 'group') {
      const message = { platform: 'wechat', chatId, chatType, senderId, text };
      return (await runtime.invoke(flow, 'chat.pre_reply@1', { message, localWechat: true }, { chatId })).action;
    },
    tick: () => runtime.invoke(flow, 'task.tick@1', { scheduledAt: Date.now(), now: Date.now(), settings: {} }),
    restart: async () => { await runtime.stop(); boot(); },
    finish: () => fs.writeFileSync(path.join(data, 'result.ready'), 'fixture'),
    revoke: () => writeGrant(false),
    loseReceipt() {
      const call = runtime.hostCall;
      runtime.hostCall = async (...args) => {
        const result = await call(...args);
        if (args[0] === 'message.send@1') throw Object.assign(new Error('fixture'), { code: 'host_capability_failed' });
        return result;
      };
    },
  };
}

test('只接受原会话和原发起人确认，拒绝不启动，轮询期间普通聊天放行，重启后只回原群一次', async t => {
  const { gate, tick, restart, finish, reminders } = fixture(t);
  assert.equal(await gate('A', 'first', 'begin'), 'skip');
  assert.equal(await gate('B', 'first', 'accept'), 'pass');
  assert.equal(await gate('A', 'second', 'accept'), 'pass');
  assert.equal(await gate('A', 'first', 'accept', 'private'), 'pass');
  assert.equal((await tick()).phase, 'awaiting');
  assert.equal(await gate('A', 'first', 'decline'), 'skip');
  assert.equal((await tick()).phase, 'declined');
  assert.equal(await gate('A', 'first', 'begin'), 'skip');
  assert.equal(await gate('A', 'first', 'accept'), 'skip');
  assert.equal((await tick()).phase, 'working');
  assert.equal(await gate('A', 'first', 'ordinary'), 'pass');
  assert.equal(await gate('B', 'second', 'ordinary'), 'pass');
  assert.deepEqual(reminders.items.map(item => item.text), ['confirm?', 'confirm?']);
  await restart();
  finish();
  const receipt = await tick();
  assert.equal(receipt.status, 'queued');
  assert.equal(receipt.confirmed, false);
  await restart();
  assert.equal((await tick()).id, receipt.id);
  const results = reminders.items.filter(item => item.text === 'synthetic result');
  assert.equal(results.length, 1);
  assert.equal(results[0].id, receipt.id);
  assert.ok(reminders.items.every(item => item.wxid === 'A' && item.chatType === 'group'));
  assert.ok(reminders.due().some(item => item.id === receipt.id));
  assert.equal((await tick()).status, 'sending');
  assert.equal(reminders.ack(receipt.id, { uncertain: true }).ok, true);
  const unknown = await tick();
  assert.equal(unknown.status, 'unconfirmed');
  assert.equal(unknown.confirmed, false);
  assert.equal(reminders.items.length, 3);
});

test('撤权后待发结果不能领取，原插件也不能继续执行', async t => {
  const { gate, tick, finish, revoke, reminders } = fixture(t);
  await gate('A', 'first', 'begin');
  await gate('A', 'first', 'accept');
  finish();
  const receipt = await tick();
  revoke();
  assert.deepEqual(reminders.due(), []);
  assert.equal(reminders.items.find(item => item.id === receipt.id).status, 'cancelled');
  await assert.rejects(tick(), { code: 'grant_revoked' });
});

test('结果已入队但回执丢失，恢复后先核对原任务，不重复发送', async t => {
  const { gate, tick, finish, loseReceipt, restart, reminders } = fixture(t);
  await gate('A', 'first', 'begin');
  await gate('A', 'first', 'accept');
  finish();
  loseReceipt();
  // Worker 的失败统一封装成 plugin_error，队列和持久状态用于核对实际副作用。
  await assert.rejects(tick(), { code: 'plugin_error' });
  assert.equal(reminders.items.filter(item => item.text === 'synthetic result').length, 1);
  await restart();
  assert.equal((await tick()).phase, 'submitting');
  assert.equal(reminders.items.filter(item => item.text === 'synthetic result').length, 1);
});
