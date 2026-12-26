'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { Bot } = require('../src/pipeline/bot');
const { Store } = require('../src/memory/store');
const { DEFAULT_CONFIG } = require('../src/infra/config');
const { brief } = require('../src/pipeline/chatAgentTools');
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
