'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const { Bot } = require('../src/pipeline/bot');
const { Store } = require('../src/memory/store');
const { DEFAULT_CONFIG } = require('../src/infra/config');
const { createStreamingChat } = require('../src/services/streamingChat');

function makeBot({ agent = false, reply }) {
  const config = JSON.parse(JSON.stringify(DEFAULT_CONFIG));
  config.agentTools.enabled = agent;
  config.websearch.enabled = false;
  config.persona.master = { names: ['Master'], wxids: ['wxid_test_master'] };
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-dsml-leak-'));
  config.paths = { root: dir, dataDir: path.join(dir, 'data'), configFile: path.join(dir, 'config.json'), settingsFile: path.join(dir, 'data/settings.json') };
  fs.writeFileSync(config.paths.configFile, JSON.stringify(config));
  const store = new Store({ file: path.join(dir, 'store.json'), limits: config.memory });
  const logs = [];
  const logger = {};
  for (const level of ['info', 'warn', 'error', 'debug']) logger[level] = message => logs.push(String(message));
  const llm = {
    isMock: false, model: 'fake', reload() {}, describe() { return {}; },
    supportsTextAgent: () => true,
    complete: async input => (input.purpose === 'chat' ? reply : '{"need":false}'),
    stream: async function* () { yield reply.slice(0, 5); yield reply.slice(5); },
  };
  const bot = new Bot({ config, store, llm, logger, mockChunkDelayMs: 0 });
  return {
    bot, store, logs,
    cleanup() {
      store.close();
      fs.rmSync(dir, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 });
    },
  };
}

let seq = 0;
const msg = text => ({
  platform: 'wechat', chatId: 's1', chatType: 'private', senderId: 'u1', senderName: '小海',
  text, msgId: 'dsml-' + (++seq),
});

const assistantRows = ({ bot, store }, message) => store.messages(bot.sessionKey(message), 20)
  .filter(row => row.role === 'assistant').map(row => String(row.text || ''));

async function streamAll(bot, message) {
  const events = [];
  for await (const event of createStreamingChat(bot)(message)) events.push(event);
  return events;
}

const LEAK = /DSML|context_lookup|invoke|parameter/i;

// 截图里的形态：竖线两侧带空格，末尾截断在 string。
const spacedTruncated = '< | DSML | calls>\n< | DSML | invoke name="context_lookup">\n< | DSML | parameter name="kind" string';
const spacedFull = '< | DSML | calls>\n< | DSML | invoke name="context_lookup">\n< | DSML | parameter name="kind" string="true">weather</ | DSML | parameter>\n</ | DSML | invoke>\n</ | DSML | calls>';
const tightTruncated = '<｜DSML｜ calls>\n<｜DSML｜ invoke name="context_lookup"> <｜DSML｜ parameter name="kind" string="true">weather</｜DSML｜ parame ✨';
const asciiFull = '<|DSML|calls>\n<|DSML|invoke name="context_lookup"><|DSML|parameter name="kind" string="true">weather</|DSML|parameter></|DSML|invoke></|DSML|calls>';
const prefixed = '我来查一下温州的天气。\n<｜DSML｜calls>\n<｜DSML｜invoke name="context_lookup">';
const closingOnly = 'weather</｜DSML｜parameter>';
const cutAtEnd = '< | DSML |';

const leaks = [
  ['spaced truncated (reported)', spacedTruncated],
  ['spaced full', spacedFull],
  ['tight truncated', tightTruncated],
  ['ascii full', asciiFull],
  ['prose before DSML', prefixed],
  ['closing fragment only', closingOnly],
  ['marker cut at end of output', cutAtEnd],
];

for (const agent of [true, false]) {
  const mode = agent ? 'agent' : 'plain';
  for (const [label, reply] of leaks) {
    test('非流式拦截 DSML 泄漏 [' + mode + '] ' + label, async t => {
      const ctx = makeBot({ agent, reply });
      t.after(ctx.cleanup);
      const message = msg('今天温州天气');
      const out = await ctx.bot.handle(message);
      assert.equal(out.action, 'reply');
      assert.doesNotMatch(String(out.reply || ''), LEAK);
      assert.equal(out.bubbles.length, 1, '拦截后只发一条失败提示，不再拆成多条');
      for (const bubble of out.bubbles) assert.doesNotMatch(bubble, LEAK);
      assert.match(out.bubbles.join(''), /深海线路打结了/);
      const rows = assistantRows(ctx, message);
      assert.equal(rows.length, 1);
      assert.doesNotMatch(rows[0], LEAK);
      assert.ok(ctx.logs.every(line => !/context_lookup/.test(line)), '日志不能带出 DSML 原文');
      if (!agent || reply.startsWith('< |')) {
        assert.ok(ctx.logs.some(line => line.includes('stage=dsml_leak')), '应记录失败阶段');
      }
    });

    test('流式拦截 DSML 泄漏 [' + mode + '] ' + label, async t => {
      const ctx = makeBot({ agent, reply });
      t.after(ctx.cleanup);
      const message = msg('今天温州天气');
      const events = await streamAll(ctx.bot, message);
      const deltas = events.filter(event => event.type === 'delta').map(event => event.text).join('');
      const done = events.at(-1);
      assert.equal(done.type, 'done');
      assert.doesNotMatch(deltas, LEAK);
      assert.doesNotMatch(String(done.text || ''), LEAK);
      for (const bubble of done.bubbles || []) assert.doesNotMatch(bubble, LEAK);
      assert.match(String(done.text || ''), /深海线路打结了/);
      for (const row of assistantRows(ctx, message)) assert.doesNotMatch(row, LEAK);
    });
  }
}

const normals = [
  ['中文', '温州今天多云，出门记得带伞。'],
  ['英文', 'Wenzhou is cloudy today, take an umbrella.'],
  ['竖线', '表格写法是 a | b | c，或者 A|B。'],
  ['尖括号', '如果 a < b 且 c > d，就输出 <ok>。'],
  ['提到 DSML', 'DSML 是一种标记格式，写作 DSML | calls 这种形式。'],
  ['尖括号加竖线', '比较 <a|b> 和 < | x | > 的区别'],
];

for (const agent of [true, false]) {
  const mode = agent ? 'agent' : 'plain';
  for (const [label, reply] of normals) {
    test('正常回复不被误拦 [' + mode + '] ' + label, async t => {
      const ctx = makeBot({ agent, reply });
      t.after(ctx.cleanup);
      const out = await ctx.bot.handle(msg('随便聊聊'));
      assert.equal(out.action, 'reply');
      assert.equal(out.bubbles.join('\n'), reply);
      assert.ok(!ctx.logs.some(line => line.includes('stage=dsml_leak')));

      const streamCtx = makeBot({ agent, reply });
      t.after(streamCtx.cleanup);
      const events = await streamAll(streamCtx.bot, msg('随便聊聊'));
      assert.equal(events.at(-1).text, reply);
    });
  }
}
