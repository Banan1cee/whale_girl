'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const { startServer } = require('../server');

test('/api/status：budget.lastUsage 字段齐全，且不含 apiKey / 消息正文', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-usage-api-'));
  fs.writeFileSync(path.join(dir, 'config.json'), JSON.stringify({ watchConfig: false, server: { port: 0, openBrowser: false } }));
  const app = await startServer({ root: dir, env: { WHALE_LOG_FILE: '' }, port: 0, host: '127.0.0.1', openBrowser: false });
  try {
    app.runtime.bot.lastUsage = {
      promptTokens: 2489,
      cacheHitTokens: 1234,
      cacheMissTokens: 1255,
      completionTokens: 87,
      hitRate: 1234 / 2489,
      estimatedPromptTokens: 2610,
      ratio: (2610 - 2489) / 2610,
      cost: { cny: 0.00042, band: 'idle', model: 'deepseek-flash' },
      at: Date.now(),
      // 故意混进来的东西：接口必须白名单过滤掉
      apiKey: 'sk-should-never-leak-0123456789',
      text: '这条消息正文不该出现在状态接口里',
    };

    const body = await (await fetch(app.url + '/api/status')).json();
    const u = body.budget && body.budget.lastUsage;
    assert.ok(u, 'budget.lastUsage 必须存在');

    for (const key of ['promptTokens', 'cacheHitTokens', 'cacheMissTokens', 'completionTokens',
      'hitRate', 'estimatedPromptTokens', 'ratio', 'cost', 'at']) {
      assert.ok(Object.prototype.hasOwnProperty.call(u, key), '缺字段：' + key);
    }
    assert.equal(u.promptTokens, 2489);
    assert.equal(u.cacheHitTokens, 1234);
    assert.equal(u.completionTokens, 87);
    assert.equal(u.cost.cny, 0.00042);
    assert.equal(u.cost.band, 'idle');
    assert.equal(u.cost.model, 'deepseek-flash');

    const raw = JSON.stringify(u);
    assert.ok(!raw.includes('sk-should-never-leak'), '不能泄露 API Key');
    assert.ok(!raw.includes('这条消息正文'), '不能带消息正文');
    assert.ok(!Object.prototype.hasOwnProperty.call(u, 'apiKey'), 'lastUsage 里不该有 apiKey');
  } finally {
    await app.close();
    fs.rmSync(dir, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 });
  }
});
