'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { Bot } = require('../src/pipeline/bot');
const { Store } = require('../src/memory/store');
const { DEFAULT_CONFIG } = require('../src/infra/config');

let sequence = 0;
function fixture(t, options = {}) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-t01-quota-'));
  const config = structuredClone(DEFAULT_CONFIG);
  config.paths = { root, dataDir: root, settingsFile: path.join(root, 'settings.json') };
  config.env = { autoDetect: false };
  config.websearch = { enabled: false };
  config.links.enabled = false;
  config.group = { ...config.group, requireAt: false, freeChatChance: 1, maxRepliesPerMinute: 30, cooldownSec: 0, ...options.group };
  config.persona.master = { names: ['FixtureOwner'], wxids: ['fixture-owner'] };
  let clock = Date.parse('2026-11-14T08:00:00Z');
  const store = new Store({ file: path.join(root, 'store.json'), limits: config.memory, now: () => clock });
  const llm = options.llm || { isMock: false, model: 'fixture', async complete() { return 'fixture answer'; } };
  const bot = new Bot({ config, store, llm, logger: null, now: () => new Date(clock), rng: () => 0.99,
    calibration: { trimScale: () => 1, apply: n => ({ scale: 1, calibrated: n, n: 0 }) } });
  const control = { pre: 'pass', ...options };
  const hooks = [];
  // 旧的 messagePlugins 钩子已退役；用统一 capability 调度 seam 注入合成插件。
  // pre=skip 用「生成插件返回空」表达，pre=wake 用「接管插件存在」表达，
  // 由 Bot.decide 自己证明静音/禁用闸优先于插件。
  bot.pluginRuntime.installed = () => {
    const list = [];
    if (control.generated !== undefined || control.throwHook === 'chat.generate' || control.pre === 'skip') {
      list.push({ id: 'fixture-generate', provides: { 'chat.generate@1': { mode: 'replace', scope: 'all' } }, settings: {}, executionTimeoutMs: 30000 });
    }
    if (control.pre === 'wake') {
      list.push({ id: 'fixture-handle', provides: { 'chat.handle@1': { mode: 'replace', scope: 'all' } }, settings: {}, executionTimeoutMs: 30000 });
    }
    return list;
  };
  bot.pluginRuntime.invoke = async (flow, capability) => {
    hooks.push(capability);
    if (capability === 'chat.generate@1') {
      if (control.throwHook === 'chat.generate') throw new Error('fixture hook failure');
      if (control.generated !== undefined) return { text: control.generated };
      return { text: '' };
    }
    return { action: 'ignore', reason: 'plugin_wake' };
  };
  t.after(() => {
    store.close();
    assert.equal(path.dirname(root), os.tmpdir());
    assert.ok(path.basename(root).startsWith('whale-t01-quota-'));
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 });
  });
  return { bot, store, config, control, hooks, now: () => clock, advance: ms => { clock += ms; } };
}
function message(id, extra = {}) {
  return { platform: 'web', chatId: id, chatType: 'group', senderId: 'fixture-user', senderName: 'FixtureUser',
    text: 'fixture question', msgId: 't01-' + (++sequence), ...extra };
}
function state(f, msg) { return f.store.ensureSession(f.bot.sessionKey(f.bot.normalize(msg)), msg).state; }

test('group leak guard uses the safe reply as the only public and persisted output', async t => {
  const f = fixture(t);
  // 纯合成标记（不是任何真实聊天内容）：命中 leakGuard 的「来源泄漏」规则。
  const synthetic = '你上次跟我说过这件事';
  f.bot.llm.complete = async () => synthetic;
  const msg = message('leak-guard', { atMe: true });
  const result = await f.bot.handle(msg);
  assert.equal(result.action, 'reply');
  assert.equal(result.reply, '这个我不清楚呀');
  assert.deepEqual(result.bubbles, ['这个我不清楚呀']);
  assert.ok(!JSON.stringify(result).includes(synthetic), '公开结果不能再带原文');
  const key = f.bot.sessionKey(f.bot.normalize(msg));
  const rows = f.store.messages(key, 100).filter(m => m.role === 'assistant');
  assert.equal(rows.at(-1).text, '这个我不清楚呀', '持久化也必须是安全正文');
  assert.ok(!rows.at(-1).text.includes(synthetic));
});

test('nickname-only master match cannot produce admin hints for muted nonowners', async t => {
  const f = fixture(t);
  // 昵称命中主人名单但 senderId 未绑定：只能算普通群友，且已被静音。
  const m = message('nickname-admin', { atMe: true, text: '管理状态', senderName: 'FixtureOwner', senderId: 'not-the-owner' });
  state(f, m).mutedUntil = f.now() + 600000;
  const result = await f.bot.decide(m);
  assert.equal(result.action, 'ignore');
  assert.equal(result.reason, 'muted');
  assert.equal(result.commandType, undefined);
});
