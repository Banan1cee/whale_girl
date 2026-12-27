'use strict';

// 保留 4.6.4 修复的按群限额、点名与引用判定，避免新路由只看原始文本。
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
  config.env.autoDetect = false;
  config.group.maxRepliesPerMinute = 30;
  config.group.requireAt = false;
  config.group.freeChatChance = 1;
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-global-cap-'));
  const store = new Store({ file: path.join(dir, 'store.json'), limits: config.memory });
  const bot = new Bot({
    config,
    store,
    llm: { isMock: true, model: 'mock', reload() {}, describe() { return {}; } },
    logger: null,
    mockChunkDelayMs: 0,
  });
  return {
    bot,
    config,
    cleanup() {
      store.close();
      fs.rmSync(dir, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 });
    },
  };
}

let seq = 0;
const groupMsg = (text, chatId) => ({
  platform: 'wechat',
  chatId,
  chatType: 'group',
  senderId: 'wxid_someone',
  senderName: '路人甲',
  text,
  atMe: false,
  msgId: 'g-' + (seq += 1),
});

const g = (text, extra = {}) => ({
  platform: 'wechat', chatId: 'g-call', chatType: 'group',
  senderId: 'wxid_stranger', senderName: '路人', text, chatTitle: '深海鱼塘', ...extra,
});

test('群聊唤醒时只移除开头的呼叫，保留正文中作为主语和宾语的名字', t => {
  const { bot, cleanup } = makeBot();
  t.after(cleanup);
  bot.config.persona.aliases = ['大肥鱼', '小鲸'];
  for (const [text, expected] of [
    ['@大肥鱼你知道自己叫大肥鱼吗？', '你知道自己叫大肥鱼吗？'],
    ['@鲸鲸\u2005大肥鱼是谁？', '大肥鱼是谁？'],
    ['大肥鱼，鲸鲸和大肥鱼是同一个人吗', '鲸鲸和大肥鱼是同一个人吗'],
    ['你知道自己叫大肥鱼吗', '你知道自己叫大肥鱼吗'],
    ['大肥鱼是谁呀', '大肥鱼是谁呀'],
    ['@大肥鱼\u2005', ''],
  ]) {
    const prepared = bot.prepareIncoming(g(text));
    assert.equal(prepared.atMe, true, text);
    assert.equal(prepared.msg.cleanText, expected, text);
    assert.equal(prepared.clean.text, expected, text);
  }
  const other = bot.prepareIncoming(g('@小鲸鱼 你好'));
  assert.equal(other.clean.text, '@小鲸鱼 你好');
  assert.equal(other.atMe, false);
});

test('群内插话只查当前群的分钟限额，读不存在的会话不落盘', async (t) => {
  const { bot, config, cleanup } = makeBot();
  t.after(cleanup);
  config.group.maxRepliesPerMinute = 1;
  const group = groupMsg('大家早上好', 'first');
  const key = bot.sessionKey(group);
  const reads = [];
  const readMessages = bot.store.messages.bind(bot.store);
  bot.store.messages = (id, limit) => {
    if (limit === 200) reads.push(id);
    return readMessages(id, limit);
  };
  bot.store.appendMessage(key, { role: 'assistant', text: '早', ts: Date.now() - 500 });
  assert.equal((await bot.decide(group)).reason, 'minute_cap');
  assert.ok(reads.includes(key));
  assert.ok(!reads.includes(undefined));
  assert.equal(bot.store.chatStore.chats.has(''), false);
  const size = bot.store.chatStore.chats.size;
  assert.deepEqual(bot.store.messages(undefined), []);
  assert.deepEqual(bot.store.messages('wechat:g:unseen'), []);
  assert.equal(bot.store.chatStore.chats.size, size);
  assert.notEqual((await bot.decide(groupMsg('大家晚上好', 'other'))).reason, 'minute_cap');
});

test('群引用保留上下文，只按本次回复判断点名和提及', async (t) => {
  const { normalizeInbound } = require('../src/adapters/gateway');
  const { bot, config, cleanup } = makeBot();
  t.after(cleanup);
  config.persona.name = '鲸鲸';
  config.group.freeChatChance = 0;
  const envelope = (reply) => normalizeInbound({
    chat_type: 'group', chat_id: 'fixture', sender_id: 'peer', self_names: ['鲸鲸'],
    text: '（引用甲「@鲸鲸 @小林 开麦」）' + reply, quote_reply_text: reply,
  }, 'wechat');
  const passive = bot.prepareIncoming(envelope('哈哈哈'));
  assert.equal(passive.atMe, false);
  assert.deepEqual(passive.mentionedNames, []);
  assert.match(passive.clean.text, /引用甲/);
  assert.equal((await bot.decide(envelope('哈哈哈'))).action, 'ignore');
  const other = bot.prepareIncoming(envelope('@小红 你看'));
  assert.equal(other.atMe, false);
  assert.deepEqual(other.mentionedNames, ['小红']);
  assert.equal(bot.prepareIncoming(envelope('@鲸鲸 你看')).atMe, true);
  assert.equal(bot.prepareIncoming({ ...envelope('哈哈哈'), replyToBot: true }).msg.addressedToBot, true);
});
