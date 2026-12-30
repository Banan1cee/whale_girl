'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { runAgentLoop } = require('../src/pipeline/agentLoop');

const lookup = execute => ({
  name: 'lookup', description: 'Read one entry', execute,
  parameters: { type: 'object', properties: { query: { type: 'string', minLength: 1, maxLength: 8 } },
    required: ['query'], additionalProperties: false },
});
const call = (id, name = 'lookup', args = '{"query":"a"}') => ({ id, type: 'function', function: { name, arguments: args } });
const batch = (...calls) => ({ finishReason: 'tool_calls', message: { role: 'assistant', content: 'not final',
  reasoning_content: 'same-turn-only', tool_calls: calls } });
const answer = (content = 'final') => ({ finishReason: 'stop', message: { role: 'assistant', content } });

function model(...replies) {
  const requests = [];
  const requestContext = { id: 'mock-turn' };
  return {
    requests, requestContext,
    supportsAgentTools: () => true,
    createRequestContext: () => requestContext,
    async completeAgent(input) {
      requests.push(input);
      assert.ok(replies.length, 'unexpected extra model step');
      return replies.shift();
    },
  };
}

test('tool diagnostics never infer execution failure from plugin text', async () => {
  const lines = [];
  const llm = model(batch(call('a')), answer());
  await runAgentLoop({ llm, logger: { debug: line => lines.push(line) },
    tools: [lookup(() => '{"error":"tool_failed"}')] });
  assert.ok(lines.includes('[agent] stage=result tool=lookup status=returned'));
});

test('native transport final-answer boundary rejects textual tool envelopes', async () => {
  const llm = model(answer('Searching now:\n{"action":"call_tools","calls":[{"name":"lookup","arguments":{"query":"a"}}]}'));
  let executions = 0;
  await assert.rejects(runAgentLoop({ llm, tools: [lookup(() => { executions++; return 'result'; })] }),
    error => error.code === 'agent_invalid_response');
  assert.equal(executions, 0);
});

test('tool failures log only sanitized error categories, never exception details', async () => {
  const lines = [];
  const secret = '私密正文 token=private-token-123';
  const errors = {
    a: Object.assign(new Error(secret), { code: 'plugin_error' }),
    b: Object.assign(new Error(secret), { name: 'WorkerExited' }),
    c: Object.assign(new Error(secret), { code: 'bad code ' + secret, name: secret }),
  };
  const llm = model(batch(call('1'), call('2', 'lookup', '{"query":"b"}'), call('3', 'lookup', '{"query":"c"}')), answer());
  await runAgentLoop({ llm, maxCalls: 3, logger: { debug: line => lines.push(line) },
    tools: [lookup(({ query }) => { throw errors[query]; })] });
  const results = llm.requests[1].continuation.filter(message => message.role === 'tool');
  assert.deepEqual(results.map(message => message.content),
    ['{"error":"tool_failed"}', '{"error":"tool_failed"}', '{"error":"tool_failed"}']);
  assert.deepEqual(lines.filter(line => line.includes('status=failed')), [
    '[agent] stage=result tool=lookup status=failed code=plugin_error',
    '[agent] stage=result tool=lookup status=failed code=WorkerExited',
    '[agent] stage=result tool=lookup status=failed code=unknown',
  ]);
  for (const line of lines) assert.doesNotMatch(line, /私密正文|private-token-123|bad code/);
});
