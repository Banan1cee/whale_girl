'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const { Bot } = require('../src/pipeline/bot');
const { Store } = require('../src/memory/store');
const { DEFAULT_CONFIG } = require('../src/infra/config');

function makeBot({ config = JSON.parse(JSON.stringify(DEFAULT_CONFIG)) } = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-smart-'));
  const store = new Store({ file: path.join(dir, 'store.json'), limits: config.memory });
  const bot = new Bot({
    config, store, logger: null, mockChunkDelayMs: 0,
    llm: { isMock: true, model: 'mock', reload() {}, describe() { return {}; } },
  });
  return { bot, config, store, cleanup() { store.close(); fs.rmSync(dir, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 }); } };
}


test('群里只记当前说话人的自述（记在群卡，不串私聊）', async () => {
  const { bot, store, cleanup } = makeBot();
  await bot.decide({
    platform: 'wechat', chatId: 'g1', chatType: 'group',
    senderId: 'u-a', senderName: '甲', text: '@鲸鲸 我叫王大锤', atMe: true, chatTitle: '深海鱼塘',
  });
  const groupNotes = store.listNotes('wechat:g:g1').flatMap((x) => x.notes);
  assert.ok(groupNotes.some((n) => n.includes('王大锤')), '群卡要记当前说话人的自述');
  assert.equal(store.listNotes('wechat:u:g1').flatMap((x) => x.notes).length, 0, '不能写进同名私聊');
  cleanup();
});
