'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const { Store } = require('../src/memory/store');
const relations = require('../src/memory/relations');

const GROUP = 'wechat:g:g1';

function makeStore(limits = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-rel-'));
  const store = new Store({ file: path.join(dir, 'data', 'store.json'), logger: null, limits });
  return {
    store,
    dir,
    cleanup() {
      try { store.close(); } catch { /* ignore */ }
      fs.rmSync(dir, { recursive: true, force: true, maxRetries: 8, retryDelay: 60 });
    },
  };
}

function ensureGroup(store, key = GROUP) {
  return store.chatStore.ensureChat(key, { platform: 'wechat', chatType: 'group', title: '深海鱼塘' });
}

/* ------------------------------ 6. 跨群隔离 ------------------------------ */

test('跨群隔离：写别群的关系抛 MEMORY_CHAT_MISMATCH', () => {
  const list = [];
  assert.throws(
    () => relations.upsert(list, {
      a: 'u-a', b: 'u-b', text: '同事', source: { chatId: 'wechat:g:g2', messageIds: [] },
    }, { chatId: GROUP }),
    (err) => err && err.code === 'MEMORY_CHAT_MISMATCH',
  );
  assert.equal(list.length, 0, '抛错时不能留下半条边');
});

test('跨群隔离：读盘时别的群的边被过滤', () => {
  const { store, dir, cleanup } = makeStore();
  try {
    const chat = ensureGroup(store);
    store.flush();
    const metaFile = path.join(chat.dir, 'meta.json');
    const meta = JSON.parse(fs.readFileSync(metaFile, 'utf8'));
    meta.relations = [
      { id: 'rel_x', a: 'u-a', b: 'u-b', text: '同事', confidence: 0.8, source: { chatId: GROUP, messageIds: [] }, createdAt: 1, updatedAt: 1 },
      { id: 'rel_y', a: 'u-a', b: 'u-c', text: '朋友', confidence: 0.8, source: { chatId: 'wechat:g:g2', messageIds: [] }, createdAt: 1, updatedAt: 1 },
    ];
    fs.writeFileSync(metaFile, JSON.stringify(meta), 'utf8');
    store.reloadFromDisk();

    const loaded = store.chatStore.chats.get(GROUP);
    assert.equal(loaded.meta.relations.length, 1, '别的群写进来的边必须被丢掉');
    assert.equal(loaded.meta.relations[0].text, '同事');
    assert.ok(dir);
  } finally {
    cleanup();
  }
});

/* ------------------------------ 9. 脱敏 ------------------------------ */

test('关系文本含敏感词时过 sanitizeForModel', () => {
  const list = [];
  const edge = relations.upsert(list, {
    a: 'u-a', b: 'u-b', text: '傻逼同事', confidence: 0.8,
    source: { chatId: GROUP, messageIds: ['m1'] },
  }, { chatId: GROUP, now: 1000 });
  const block = relations.renderMentionBlock({ name: '小明', edge });
  assert.ok(!block.includes('傻逼'), '提示词里不能出现原始敏感词：' + block);
  assert.ok(block.includes('***'));
});
