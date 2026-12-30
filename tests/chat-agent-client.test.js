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

test('malformed or prose-prefixed JSON tool envelopes are rejected before final-answer delivery', async t => {
  const request = '{"action":"call_tools","calls":[{"name":"weather_lookup","arguments":{"city":"杭州"}}]}';
  for (const [label, content] of [
    ['prose before a valid request', `I will search now.\n${request}`],
    ['prose before a fenced request', `Searching now:\n\`\`\`json\n${request}\n\`\`\``],
    ['inline request after a preface', `Searching now: ${request}`],
    ['complete calls without action', '{"calls":[{"name":"weather_lookup","arguments":{"city":"杭州"}}]}'],
    ['truncated action request', '{"action":"call_tools","calls":[{"name":"weather_lookup"'],
    ['truncated reordered request', '{"calls":[{"name":"weather_lookup","arguments":{'],
    ['arguments before tool name', '{"calls":[{"arguments":{"city":"杭州"},"name":"weather_lookup"'],
    ['native tool call text', '{"tool_calls":[{"type":"function","function":{"name":"weather_lookup","arguments":"{}"}}]}'],
    ['prose before a truncated request', 'Searching now:\n{"calls":[{"name":"weather_lookup"'],
  ]) await t.test(label, async () => {
    const { client } = makeClient([content]);
    let executions = 0;
    await assert.rejects(runAgentLoop({
      llm: createChatAgentClient(client), turns: [],
      tools: [{ name: 'weather_lookup', description: 'Weather', parameters: { type: 'object' },
        execute: async () => { executions++; return 'sunny'; } }],
    }), error => error.code === 'agent_invalid_response');
    assert.equal(executions, 0);
  });
});

test('ordinary prose discussing tool JSON syntax remains an assistant answer', async () => {
  const content = 'The tool protocol uses JSON with an action field named call_tools and a calls array.';
  const { client } = makeClient([content]);
  const answer = await runAgentLoop({ llm: createChatAgentClient(client), turns: [], tools: [] });
  assert.equal(answer, content);
});

test('ordinary inline JSON field examples are not treated as executable tool requests', async () => {
  const content = 'The documentation uses {"action":"call_tools"} as an example of an action field.';
  const llm = { complete: async () => content };
  assert.equal(await runAgentLoop({ llm: createChatAgentClient(llm), turns: [], tools: [] }), content);
});

test('a complete standalone JSON tool request still executes through the agent loop', async () => {
  const request = '{"action":"call_tools","calls":[{"name":"weather_lookup","arguments":{"city":"杭州"}}]}';
  const { client } = makeClient([request, '杭州天气晴朗。']);
  let executions = 0;
  const answer = await runAgentLoop({
    llm: createChatAgentClient(client), turns: [],
    tools: [{ name: 'weather_lookup', description: 'Weather', parameters: {
      type: 'object', properties: { city: { type: 'string' } }, required: ['city'],
    },
      execute: async args => { executions++; assert.equal(args.city, '杭州'); return 'sunny'; } }],
  });
  assert.equal(answer, '杭州天气晴朗。');
  assert.equal(executions, 1);
});

test('plain-text clients without the control-response callback still reject malformed tool text', async () => {
  const llm = { complete: async () => 'Searching now:\n{"calls":[{"name":"weather_lookup"' };
  await assert.rejects(runAgentLoop({ llm: createChatAgentClient(llm), turns: [], tools: [] }),
    error => error.code === 'agent_invalid_response');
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
