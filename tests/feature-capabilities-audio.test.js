'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { createHash } = require('node:crypto');
const { PluginHost } = require('../src/services/pluginHost');
const { ReminderService } = require('../src/services/reminderService');

const call = 'message.sendAudio@1';
const url = 'https://cdn.example.org/a.wav?signature=private';
function wav(samples = 8000) {
  const bytes = Buffer.alloc(44 + samples * 2);
  bytes.write('RIFF'); bytes.writeUInt32LE(bytes.length - 8, 4);
  bytes.write('WAVEfmt ', 8); bytes.writeUInt32LE(16, 16);
  bytes.writeUInt16LE(1, 20); bytes.writeUInt16LE(1, 22);
  bytes.writeUInt32LE(8000, 24); bytes.writeUInt32LE(16000, 28);
  bytes.writeUInt16LE(2, 32); bytes.writeUInt16LE(16, 34);
  bytes.write('data', 36); bytes.writeUInt32LE(samples * 2, 40);
  return bytes;
}
function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-voice-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const config = { root, paths: { dataDir: root }, reminder: { enabled: true } };
  const plugin = { id: 'local', packageHash: 'hash', epoch: 'epoch', authRevision: 'revision',
    calls: [call, 'message.status@1'], pluginData: path.join(root, 'plugin-data') };
  fs.mkdirSync(plugin.pluginData);
  const file = path.join(plugin.pluginData, 'private-source.wav');
  fs.writeFileSync(file, wav());
  const reminders = new ReminderService(config);
  reminders.pluginAllowed = (row, name) => name === call && row.pluginId === plugin.id;
  const runtime = { config, reminders, plugins: { isApproved: () => true } };
  const host = new PluginHost(runtime);
  const send = (source, options) => host.call(call,
    { chatId: 'peer', name: '目标', chatType: 'group', ...source }, plugin, options);
  const outbox = path.join(root, 'plugin-audio-outbox');
  return { root, host, plugin, runtime, reminders, send, file, outbox };
}

for (const source of ['file', 'relative', 'url']) test('原音频授权、快照、回执与清理 ' + source, async t => {
  const f = fixture(t);
  f.runtime.fetchImpl = async (href, options) => {
    assert.equal(href, url);
    assert.equal(options.redirect, 'manual');
    return new Response(wav(), { headers: { 'content-type': 'audio/wav' } });
  };
  const result = await f.send(source === 'url' ? { url } : { file: source === 'file' ? f.file : path.basename(f.file) });
  assert.deepEqual(result, { id: result.id, status: 'queued', confirmed: false });
  fs.writeFileSync(f.file, 'changed');
  const queue = fs.readFileSync(path.join(f.root, 'reminders.json'), 'utf8');
  assert.doesNotMatch(queue, /private-source|signature|cdn\.example/);
  const [row] = f.reminders.due();
  assert.equal(row.pluginCall, call);
  assert.equal(row.delivery, 'audio');
  assert.equal(row.wxid, 'peer');
  assert.equal(row.chatType, 'group');
  assert.equal(row.audioSha256, createHash('sha256').update(wav()).digest('hex'));
  assert.equal(row.audioSize, wav().length);
  assert.match(row.audioId, /^[a-f0-9]{32}$/);
  const stored = path.join(f.outbox, row.audioId + '.wav');
  assert.deepEqual(fs.readFileSync(stored), wav());
  assert.equal(f.reminders.ack(row.id, { uncertain: true }).ok, true);
  assert.equal(fs.existsSync(stored), false);
  const status = await f.host.call('message.status@1', { id: result.id }, f.plugin);
  assert.equal(status.status, 'unconfirmed');
  assert.equal(status.confirmed, false);
  assert.deepEqual(f.reminders.due(), []);
});

test('权限独立、来源互斥，拒绝越界及超长或损坏的 WAV', async t => {
  const f = fixture(t);
  await assert.rejects(f.host.call(call, { chatId: 'peer', file: f.file },
    { ...f.plugin, calls: ['message.send@1', 'message.sendCover@1'] }), { code: 'host_capability_not_declared' });
  for (const source of [{}, { file: f.file, url }, { file: '../other.wav' }]) {
    await assert.rejects(f.send(source), { code: 'invalid_host_capability_input' });
  }
  for (const body of [Buffer.from('not audio'), wav(4000), wav(8000 * 55 + 1), wav().subarray(0, 100)]) {
    fs.writeFileSync(f.file, body);
    await assert.rejects(f.send({ file: f.file }), { code: 'invalid_audio' });
  }
  await assert.rejects(f.send({ url: 'https://127.0.0.1/source.wav' }), { code: 'invalid_audio_url' });
  f.runtime.fetchImpl = async () => new Response(null, { status: 302 });
  await assert.rejects(f.send({ url }), { code: 'audio_redirect_blocked' });
  f.runtime.fetchImpl = async () => new Response(wav(), { headers: { 'content-type': 'audio/wav', 'content-length': '99999999' } });
  await assert.rejects(f.send({ url }), { code: 'audio_too_large' });
  assert.deepEqual(f.reminders.items, []);
});

test('用户撤回授权或入队失败后删除临时音频，取消下载不产生任务', async t => {
  const f = fixture(t);
  await f.send({ file: f.file });
  f.reminders.pluginAllowed = () => false;
  assert.deepEqual(f.reminders.due(), []);
  assert.deepEqual(fs.readdirSync(f.outbox), []);
  await assert.rejects(f.send({ file: f.file }));
  assert.deepEqual(fs.readdirSync(f.outbox), []);
  const abort = new AbortController();
  f.runtime.fetchImpl = async () => {
    abort.abort();
    return new Response(wav(), { headers: { 'content-type': 'audio/wav' } });
  };
  await assert.rejects(f.send({ url }, { signal: abort.signal }), { code: 'capability_aborted' });
  assert.equal(f.reminders.items.length, 1);
  assert.deepEqual(fs.readdirSync(f.outbox), []);
});

test('关闭提醒或超过每日额度后原音频已终止，回执可查且及时清理', async t => {
  const f = fixture(t);
  f.runtime.config.reminder.maxPerDay = 1;
  const first = await f.send({ file: f.file });
  const second = await f.send({ file: f.file });
  assert.deepEqual(f.reminders.due().map(row => row.id), [first.id]);
  assert.equal(fs.readdirSync(f.outbox).length, 1);
  const status = id => f.host.call('message.status@1', { id }, f.plugin);
  assert.equal((await status(second.id)).status, 'canceled');
  assert.ok((await status(second.id)).finishedAt);
  f.reminders.ack(first.id, { ok: true });
  f.runtime.config.reminder = { enabled: false };
  const disabled = await f.send({ file: f.file });
  assert.deepEqual(f.reminders.due(), []);
  assert.equal((await status(disabled.id)).status, 'canceled');
  assert.deepEqual(fs.readdirSync(f.outbox), []);
});

test('恢复队列时核对插件任务的授权和实际发送方式，禁止音频退回文字', async t => {
  const f = fixture(t);
  await f.send({ file: f.file });
  await f.send({ file: f.file });
  const [left, right] = f.reminders.items;
  left.pluginCall = 'message.send@1';
  right.delivery = 'text';
  assert.equal(f.reminders.save(), true);
  const restored = new ReminderService(f.runtime.config);
  restored.pluginAllowed = () => true;
  assert.deepEqual(restored.due(), []);
  assert.deepEqual(restored.items.map(row => row.status), ['cancelled', 'cancelled']);
  assert.deepEqual(fs.readdirSync(f.outbox), []);
});
