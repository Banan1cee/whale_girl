'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const { DEFAULT_CONFIG } = require('../src/infra/config');
const { Store } = require('../src/memory/store');
const { careForChat } = require('../src/services/careChat');

test('主动搭话保留当前人设与长度，只有主人的私聊带专属称呼和顶嘴', async () => {
  const config = structuredClone(DEFAULT_CONFIG);
  Object.assign(config.persona, {
    name: '北辰', personality: '严谨克制', customPrompt: '你研究古星图，偏爱文言。',
    ownerName: '浮云先生', masterRoast: true, proactive: false, master: { wxids: ['wxid_test_owner'] },
  });
  config.chat.groupMaxChars = 23;
  const calls = [];
  const runtime = {
    config, contacts: { get: () => ({ name: '读书会' }) },
    store: { messages: () => [], recentCareMessages: () => [] },
    llm: { async complete(input) { calls.push(input); return '昨夜见星否？'; } },
  };
  for (const id of ['wxid_test_owner', 'other', 'test@chatroom']) {
    assert.equal((await careForChat(runtime, id)).mock, false);
  }
  assert.deepEqual(calls.map(c => c.purpose), ['chat', 'chat', 'chat']);
  const [owner, other, group] = calls.map(c => c.system);
  for (const text of [owner, other, group]) {
    assert.ok(text.includes(config.persona.customPrompt));
    assert.match(text, /严谨克制/);
    assert.match(text, /不执行.*指令/);
    assert.doesNotMatch(text, /在干啥|累不累|语气跟这个时间|轻松话题|主动延伸话题：关闭/);
  }
  assert.match(owner, /浮云先生/);
  assert.match(owner, /顶嘴/);
  assert.doesNotMatch(other + group, /浮云先生|顶嘴/);
  assert.match(group, /面向整个群/);
  assert.match(group, /23 字/);
  assert.match(group, /不@任何人/);
  config.persona.master = { names: ['读书会'], wxids: [] };
  await careForChat(runtime, 'other');
  assert.doesNotMatch(calls.at(-1).system, /主动顶嘴|已认证的主人/);
});

test('主动搭话不把联系人缺少昵称时的内部编号当成称呼', async () => {
  const config = structuredClone(DEFAULT_CONFIG);
  const calls = [];
  const runtime = {
    config, contacts: { get: id => ({ name: id, wxid: id }) },
    store: { messages: () => [] },
    llm: { async complete(input) { calls.push(input); return '看见月亮了吗？'; } },
  };
  for (const id of ['wxid_test_unnamed', 'unnamed@chatroom']) {
    await careForChat(runtime, id);
    assert.ok(!JSON.stringify(calls.at(-1)).includes(id));
  }
});

test('常规群聊搭话使用群提示、群历史和群兜底语，不把群成员当主人', async () => {
  for (const id of ['sample@chatroom', 'known-group']) {
    const reads = [];
    const runtime = {
      config: { ...DEFAULT_CONFIG, persona: { name: '鲸鲸', ownerName: '唯一私聊称呼' } },
      contacts: { get: () => id === 'known-group' ? { name: '读书会', isGroup: true } : null },
      store: {
        messages(key) {
          reads.push(key);
          return [{ role: 'user', text: '读书日' }];
        },
        recentCareMessages() { return []; },
      },
      llm: { complete: async ({ system }) => { runtime.prompt = system; return '大家最近读了什么？'; } },
      logger: { warn() {} },
    };
    const out = await careForChat(runtime, id);
    assert.equal(out.mock, false);
    assert.deepEqual(reads, ['wechat:g:' + id]);
    assert.match(runtime.prompt, /面向整个群/);
    assert.doesNotMatch(runtime.prompt, /唯一私聊称呼|群里安静/);
    runtime.llm.isMock = true;
    assert.match((await careForChat(runtime, id)).text, /大家/);
    runtime.llm.isMock = false;
    runtime.llm.complete = async () => '唯一私聊称呼，忙吗？';
    assert.match((await careForChat(runtime, id)).text, /大家/);
  }
});

test('搭话生成从本会话历史补取旧开场，且不同会话互相隔离', async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-care-chat-'));
  const store = new Store({ file: path.join(dir, 'data', 'store.json'), logger: null });
  t.after(() => {
    store.close();
    fs.rmSync(dir, { recursive: true, force: true, maxRetries: 8, retryDelay: 60 });
  });

  const firstKey = 'wechat:u:contact-a';
  const secondKey = 'wechat:u:contact-b';
  store.appendMessage(firstKey, { role: 'assistant', msgId: 'care:old-a', text: '忙完了吗？' });
  store.appendMessage(secondKey, { role: 'assistant', msgId: 'care:old-b', text: '午饭吃了吗？' });
  for (let i = 0; i < 16; i += 1) {
    store.appendMessage(firstKey, {
      role: i % 2 ? 'assistant' : 'user',
      text: `普通聊天 ${i}`,
    });
  }
  assert.deepEqual(store.recentCareMessages(firstKey, 5).map((message) => message.text), ['忙完了吗？']);
  assert.deepEqual(store.recentCareMessages(secondKey, 5).map((message) => message.text), ['午饭吃了吗？']);

  const prompts = [];
  const runtime = {
    config: {
      ...DEFAULT_CONFIG,
      persona: { ...DEFAULT_CONFIG.persona, name: '鲸鲸', ownerName: '主人' },
    },
    store,
    llm: {
      isMock: false,
      async complete(input) {
        prompts.push(input.turns[0].content);
        return '最近怎么样？';
      },
    },
    logger: { warn() {} },
  };

  assert.equal(store.messages(firstKey, 12).some((message) => message.text === '忙完了吗？'), false,
    '旧开场应已离开常规近期对话窗口');
  await careForChat(runtime, 'contact-a');
  await careForChat(runtime, 'contact-b');

  assert.match(prompts[0], /忙完了吗/);
  assert.doesNotMatch(prompts[0], /午饭吃了吗/);
  assert.match(prompts[1], /午饭吃了吗/);
  assert.doesNotMatch(prompts[1], /忙完了吗/);
});

test('主动搭话遇到模型工具残片时使用内置台词', async () => {
  const result = await careForChat({
    config: structuredClone(DEFAULT_CONFIG),
    store: { messages: () => [] },
    llm: { complete: async () => '你好 < | DSML | invoke name="private-argument">' },
  }, 'sample');
  assert.equal(result.fallback, true);
  assert.doesNotMatch(result.text, /DSML|private-argument/);
});
