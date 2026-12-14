'use strict';

/**
 * 「她知不知道自己有什么工具」的回归测试。
 *
 * 现场问题：问她「你有啥工具」时，她会按人设否认，或者把 A 工具说成 B。
 * 根因是工具只以 function 定义发给接口，system 里一个字都没有；文本协议的接口
 * 更是只看到一段 JSON。这里锁住：系统提示词里的工具清单 = 这一轮真的会公布的
 * 工具，同一份 catalog 生成，开关一动清单就跟着动。
 */

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { Bot } = require('../src/pipeline/bot');
const { Store } = require('../src/memory/store');
const { DEFAULT_CONFIG } = require('../src/infra/config');
const { brief } = require('../src/pipeline/chatAgentTools');
const persona = require('../src/persona');
const { createHash, randomUUID } = require('node:crypto');
const sample = require('./fixtures/plugin-agent-tool/plugin.json');
const { buildPlugin } = require('./fixtures/plugin-agent-tool/build');

function fixture(t, { llm: patch = {} } = {}) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-agent-brief-'));
  const config = structuredClone(DEFAULT_CONFIG);
  config.paths = { root, dataDir: root, configFile: path.join(root, 'config.json') };
  config.agentTools = { enabled: true, webSearch: true, plugins: [] };
  const store = new Store({ file: path.join(root, 'store.json'), limits: config.memory });
  const llm = { isMock: false, supportsAgentTools: () => true, supportsWebSearch: () => false,
    reload() {}, describe() { return {}; }, ...patch };
  const bot = new Bot({ config, store, llm, logger: null, mockChunkDelayMs: 0 });
  t.after(() => { store.close(); fs.rmSync(root, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 }); });
  return bot;
}

const msg = (extra = {}) => ({ platform: 'web', chatId: 's1', chatType: 'private',
  senderId: 'u1', senderName: '测试', text: '你有啥工具？', ...extra });

const BLOCK = '【你能用的工具】';

test('提示词里列出这一轮真正会公布的工具，且只列一次', async t => {
  const bot = fixture(t);
  const decision = await bot.decide(msg());
  assert.equal(decision.action, 'reply');
  assert.equal(decision.system.split(BLOCK).length - 1, 1, '工具清单只能出现一次');
  for (const line of ['本地梗词库：', '网页搜索：', '本机信息：']) {
    assert.ok(decision.system.includes(line), '清单里应有「' + line + '」');
  }
  // 工具名是程序内部用的，不该出现在给人看的提示词里（免得被念出来）
  for (const name of ['slang_lookup', 'web_search', 'context_lookup']) {
    assert.ok(!decision.system.includes(name), '工具名不该进提示词：' + name);
  }
  assert.ok(!decision.tail.includes(BLOCK), '清单属于会话静态内容，不进每轮尾部');
});

test('关掉联网后清单跟着变：没有网页搜索，本机工具只剩时钟', async t => {
  const bot = fixture(t);
  bot.config.agentTools.webSearch = false;
  const decision = await bot.decide(msg());
  assert.ok(decision.system.includes('本机时钟：'));
  assert.ok(!decision.system.includes('网页搜索：'));
  assert.ok(brief(bot).includes('本机时钟：'));
});

test('关掉聊天只读工具后不再自述任何工具', async t => {
  const bot = fixture(t);
  bot.config.agentTools.enabled = false;
  assert.equal(brief(bot), '');
  const decision = await bot.decide(msg());
  assert.ok(!decision.system.includes(BLOCK));
});

test('原生联网模型不重复公布联网工具，但仍知道时间和所在及自带联网', async t => {
  const bot = fixture(t, { llm: { supportsWebSearch: () => true } });
  const text = brief(bot);
  assert.ok(!text.includes('网页搜索：'), '原生搜索由接口提供，不再冒充宿主工具');
  assert.ok(text.includes('联网搜索：'), '自带联网要自述，否则被问会否认');
  assert.ok(text.includes('所在地'), '联网开着时仍应说明能查所在地');
});

test('插件工具也会被自述，且不泄露插件设置', async t => {
  const bot = fixture(t);
  bot.config.features.plugins = true;
  bot.config.agentTools.plugins = [sample.id];
  const dir = path.join(bot.config.paths.dataDir, 'plugins', sample.id);
  fs.mkdirSync(path.join(dir, 'data'), { recursive: true });
  const wasm = buildPlugin();
  const manifest = Buffer.from(JSON.stringify(sample));
  const hash = data => createHash('sha256').update(data).digest('hex');
  fs.writeFileSync(path.join(dir, 'plugin.json'), manifest);
  fs.writeFileSync(path.join(dir, sample.entry), wasm);
  fs.writeFileSync(path.join(dir, 'grant.json'), JSON.stringify({ enabled: true, epoch: randomUUID(), level: 2,
    fullAccess: false, nodeFullConfirmed: false, chatConfirmed: false,
    packageHash: hash(Buffer.concat([manifest, wasm])), manifestHash: hash(manifest), entryHash: hash(wasm),
    approvedProviders: ['agent.tool@1'], approvedCalls: [], approvedDataAccess: [], settings: {} }));
  try {
    const text = brief(bot);
    assert.match(text, /（作者插件提供）/);
    assert.match(text, new RegExp(sample.agentTools.units.description.slice(0, 12).replace(/[.*+?^${}()|[\]\\]/g, '\\$&')));
    assert.doesNotMatch(text, /allowAgentQueries|apiKey|grant\.json/);
    const decision = await bot.decide(msg());
    assert.match(decision.system, /（作者插件提供）/);
  } finally { await bot.pluginRuntime.stop(); }
});

test('同一份配置下工具清单逐字节稳定，不打碎前缀缓存', async t => {
  const bot = fixture(t);
  const a = await bot.decide(msg({ chatId: 'x1', senderName: '甲' }));
  const b = await bot.decide(msg({ chatId: 'x2', senderName: '乙', text: '现在几点了' }));
  const block = s => s.slice(s.indexOf(BLOCK));
  assert.equal(block(a.system).split('\n\n【').length, block(b.system).split('\n\n【').length);
  assert.ok(b.system.includes(BLOCK));
  assert.equal(a.system.slice(a.system.indexOf(BLOCK)), b.system.slice(b.system.indexOf(BLOCK)),
    '换个人说话、换句话问，工具清单必须一字节不差');
});

test('persona 只负责拼块：没有 toolsBlock 时提示词一个字节都不变', () => {
  const config = structuredClone(DEFAULT_CONFIG);
  config.paths = { root: path.join(os.tmpdir(), 'whale-brief-persona'), dataDir: path.join(os.tmpdir(), 'whale-brief-persona') };
  const without = persona.buildPromptParts({ config, msg: { chatType: 'private', text: '在吗' } }).system;
  const empty = persona.buildPromptParts({ config, msg: { chatType: 'private', text: '在吗' }, toolsBlock: '' }).system;
  assert.equal(without, empty);
  const withBlock = persona.buildPromptParts({ config, msg: { chatType: 'private', text: '在吗' },
    toolsBlock: BLOCK + '测试清单' });
  assert.ok(withBlock.system.includes(BLOCK + '测试清单'));
  // 位置：在日期行之后（属于静态块），但仍在「当前名字与称呼」之前
  assert.ok(withBlock.system.indexOf(BLOCK) > withBlock.system.indexOf('今天是 '));
  assert.ok(!withBlock.tail.includes('测试清单'));
});
