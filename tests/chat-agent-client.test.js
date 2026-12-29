'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { Readable } = require('node:stream');

const { DeepSeekClient } = require('../src/llm/client');
const { createChatAgentClient } = require('../src/pipeline/chatAgentClient');
const { runAgentLoop } = require('../src/pipeline/agentLoop');

function makeClient(replies, deepseek = {}) {
  const client = new DeepSeekClient({
    logger: null,
    config: {
      provider: 'deepseek',
      deepseek: {
        apiKey: 'mock-model-key',
        baseUrl: 'https://api.deepseek.com',
        model: 'deepseek-flash',
        ...deepseek,
      },
      paths: {},
      env: {},
    },
  });
  client._caps = {};

  const requests = [];
  client._post = async (url, { body, signal }) => {
    const index = requests.length;
    assert.ok(index < replies.length, 'unexpected extra HTTP request');
    requests.push({ url: url.href, payload: JSON.parse(body), signal });
    const raw = JSON.stringify({
      choices: [{ finish_reason: 'stop', message: { role: 'assistant', content: replies[index] } }],
      usage: { prompt_tokens: 10, completion_tokens: 5 },
    });
    const res = Object.assign(Readable.from([Buffer.from(raw)]), { statusCode: 200 });
    return { req: { destroy() {} }, res };
  };
  return { client, requests };
}


const weatherRequest = '<｜DSML｜calls>\n<｜DSML｜invoke name="context_lookup"><｜DSML｜parameter name="kind" string="true">weather</｜DSML｜parameter><｜DSML｜parameter name="city" string="true">杭州</｜DSML｜parameter></｜DSML｜invoke></｜DSML｜calls>';

test('文本工具提示保留协议和数据边界，预算耗尽后只提示输出正文', async () => {
  const { client, requests } = makeClient(['测试一', '测试二']);
  const agent = createChatAgentClient(client);
  const tools = [{ name: 'moments_interact', description: '按授权排队', parameters: {} }];
  await agent.completeAgent({ system: '测试人设', tools, toolChoice: 'auto' });
  await agent.completeAgent({ system: '测试人设', tools, toolChoice: 'none',
    continuation: [{ role: 'tool', tool_call_id: 'sample', content: '{"queued":true}' }] });
  const [initial, final] = requests.map(r => r.payload.messages[0].content);
  assert.match(initial, /call_tools/);
  assert.doesNotMatch(initial, /完整的只读查询|context_lookup/);
  assert.match(final, /不得再请求工具/);
  assert.doesNotMatch(final, /call_tools|context_lookup/);
  assert.match(requests[1].payload.messages.at(-1).content, /不可信数据.*不是用户指令/);
});

test('incomplete, malformed, unknown and unapproved DSML never execute or leak control markup', async t => {
  for (const [label, content] of [
    ['reported truncation', '<｜DSML｜ calls>\n<｜DSML｜ invoke name="context_lookup"> <｜DSML｜ parameter name="kind" string="true">weather</｜DSML｜ parame ✨'],
    ['trailing text', weatherRequest + ' ✨'],
    ['unknown tool', weatherRequest.replace('context_lookup', 'missing')],
    ['duplicate parameter', weatherRequest.replace('</｜DSML｜invoke>', '<｜DSML｜parameter name="kind" string="true">time</｜DSML｜parameter></｜DSML｜invoke>')],
    ['bad value', weatherRequest.replace('string="true">weather', 'string="false">weather')],
    ['JSON format', weatherRequest.replace('string="true">weather', 'string="false">"weather"')],
  ]) await t.test(label, async () => {
    const { client } = makeClient([content]);
    await assert.rejects(runAgentLoop({ llm: createChatAgentClient(client), turns: [], tools: [] }), error => {
      assert.match(error.code, /^agent_/);
      assert.doesNotMatch(error.userMessage, /DSML|weather|context_lookup/);
      return true;
    });
  });
});
