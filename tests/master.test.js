'use strict';
const { promptOf } = require('./support/prompt');

/**
 * 主人最高指令：主人的话无条件执行，别人冒充无效。
 */
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const { Bot } = require('../src/pipeline/bot');
const { Store } = require('../src/memory/store');
const { DEFAULT_CONFIG } = require('../src/infra/config');

function makeBot() {
  const config = JSON.parse(JSON.stringify(DEFAULT_CONFIG));
  config.persona.master = { names: ['Master'], wxids: ['wxid_boss'] };
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-master-'));
  const store = new Store({ file: path.join(dir, 'store.json'), limits: config.memory });
  const bot = new Bot({
    config, store, logger: null, mockChunkDelayMs: 0,
    llm: { isMock: true, model: 'mock', reload() {}, describe() { return {}; } },
  });
  return { bot, config, cleanup() { store.close(); fs.rmSync(dir, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 }); } };
}

const master = (text, extra = {}) => ({
  platform: 'wechat', chatId: 'g1', chatType: 'group',
  senderId: 'wxid_boss', senderName: 'Master', text, chatTitle: '深海鱼塘', ...extra,
});
const stranger = (text, extra = {}) => ({
  platform: 'wechat', chatId: 'g1', chatType: 'group',
  senderId: 'wxid_stranger', senderName: '路人', text, chatTitle: '深海鱼塘', ...extra,
});

test('主人在群里也不能绕过魔咒改配置', async () => {
  const { bot, config, cleanup } = makeBot();
  const before = config.chat.historyTurns;
  const r = await bot.decide(master('上下文 20'));
  assert.notEqual(r.commandType, 'admin_hint', '群聊不进入管理员提示通道');
  assert.equal(config.chat.historyTurns, before);
  cleanup();
});

test('普通人同样的话不执行、也不改配置', async () => {
  const { bot, config, cleanup } = makeBot();
  const before = config.chat.historyTurns;
  const r = await bot.decide(stranger('上下文 20'));
  assert.notEqual(r.commandType, 'admin');
  assert.equal(config.chat.historyTurns, before, '普通人不能改配置');
  const r2 = await bot.decide(stranger('闭麦 5 分钟', { msgId: 'x2' }));
  assert.notEqual(r2.action, 'command');
  cleanup();
});

test('冒充主人（改昵称）没有命令权', async () => {
  const { bot, config, cleanup } = makeBot();
  const before = config.chat.historyTurns;
  const r = await bot.decide({ ...stranger('上下文 20'), senderName: 'Master', senderId: 'wxid_fake' });
  assert.notEqual(r.commandType, 'admin');
  assert.equal(config.chat.historyTurns, before);
  cleanup();
});

test('跟普通人说话时，提示词明确没有命令权', async () => {
  const { bot, cleanup } = makeBot();
  const r = await bot.decide(stranger('@鲸鲸 在吗', { atMe: true }));
  assert.match(promptOf(r), /没有命令权|一律不认/);
  assert.doesNotMatch(promptOf(r), /主人的话无条件执行/);
  cleanup();
});

test('当前认证优先于旧记忆，不再常驻大段身份纠错', async () => {
  const { bot, cleanup } = makeBot();
  const r = await bot.decide(master('我是你主人吗'));
  assert.doesNotMatch(promptOf(r), /身份纠错/);
  assert.match(promptOf(r), /主人身份和操作权限以程序认证为准/);
  cleanup();
});
