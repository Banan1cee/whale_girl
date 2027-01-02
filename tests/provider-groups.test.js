'use strict';
const assert = require('node:assert/strict');
const test = require('node:test');
const { PROVIDERS } = require('../src/infra/config');
test('provider groups preserve old routes and independent plans', () => {
  const visible = Object.entries(PROVIDERS).filter(([id]) => id !== 'tju');
  assert.equal(visible.length, 27);
  assert.deepEqual([...new Set(visible.map(([, p]) => p.group))],
    ['国内模型', '国际模型', '模型聚合平台', '本地模型', '自定义模型 API']);
  assert.match(PROVIDERS.opencode.baseUrl, /inference\/go\//);
  assert.match(PROVIDERS['opencode-zen'].baseUrl, /inference\/openai/);
  assert.equal(PROVIDERS.hunyuan.baseUrl, 'https://api.hunyuan.cloud.tencent.com/v1');
  for (const [id, p] of visible) {
    if (id === 'custom') continue;
    assert.ok(p.models.includes(p.model), id);
    assert.equal(new Set(p.models).size, p.models.length);
    for (const vision of p.visionModels || []) assert.ok(p.models.includes(vision), id);
  }
});

const { DeepSeekClient } = require('../src/llm/client');
test('Codex uses Responses, preserves calls and decodes SSE without repeated final text', async () => {
  const client = Object.assign(Object.create(DeepSeekClient.prototype), {
    provider: 'openai-codex', baseUrl: PROVIDERS.openai.baseUrl,
    _post(url, { body }) {
      assert.equal(url.pathname, '/v1/responses');
      const request = JSON.parse(body);
      assert.equal(request.store, false);
      assert.equal(request.tools[0].name, 'lookup');
      assert.equal(request.input[1].call_id, request.input[2].call_id);
      assert.equal(request.input[2].type, 'function_call_output');
      return { res: { statusCode: 200 } };
    },
  });
  const fn = { name: 'lookup', arguments: '{}' };
  await client._open({
    messages: [{ role: 'user', content: 'test' },
      { role: 'assistant', tool_calls: [{ id: 'c1', function: fn }] },
      { role: 'tool', tool_call_id: 'c1', content: 'ok' }],
    tools: [{ type: 'function', function: { name: 'lookup' } }],
  });
  const decode = event => client._decodeResponse(JSON.stringify(event));
  const response = { output: [{ type: 'message', content: [{ type: 'output_text', text: 'ok' }] }],
    usage: { input_tokens: 3, output_tokens: 2 } };
  assert.equal(decode(response).choices[0].message.content, 'ok');
  assert.equal(decode({ type: 'response.output_text.delta', delta: 'ok' }).choices[0].delta.content, 'ok');
  const done = decode({ type: 'response.completed', response });
  assert.equal(done.choices[0].delta, undefined);
  assert.equal(done.usage.prompt_tokens, 3);
  assert.equal(decode({ type: 'response.failed', response: { status: 'failed' } }).error.message, 'Responses API failed');
  client.provider = 'openai';
  assert.equal(client.endpoint(), 'https://api.openai.com/v1/chat/completions');
});

test('Go and Zen keep independent credentials across switches', () => {
  const { saveSettings, loadSettings } = require('../src/infra/config');
  const fs = require('node:fs');
  const path = require('node:path');
  const dataDir = fs.mkdtempSync(path.join(require('node:os').tmpdir(), 'provider-'));
  const cfg = { paths: { dataDir, settingsFile: path.join(dataDir, 'settings.json') } };
  try {
    saveSettings(cfg, { provider: 'opencode', apiKey: 'first' });
    saveSettings(cfg, { provider: 'opencode-zen' });
    assert.equal(loadSettings(cfg).apiKey, '');
    saveSettings(cfg, { apiKey: 'second' });
    saveSettings(cfg, { provider: 'opencode' });
    assert.equal(loadSettings(cfg).apiKey, 'first');
  } finally {
    fs.rmSync(dataDir, { recursive: true });
  }
});

test('settings API applies each preset without carrying over the previous URL or model', async () => {
  const { startServer } = require('../server');
  const fs = require('node:fs');
  const path = require('node:path');
  const root = fs.mkdtempSync(path.join(require('node:os').tmpdir(), 'preset-'));
  const app = await startServer({ root, env: {}, port: 0, openBrowser: false });
  try {
    const url = app.url + '/api/settings';
    const settings = await (await fetch(url)).json();
    for (const [provider, preset] of Object.entries(PROVIDERS)) {
      if (!preset.group || provider === 'custom') continue;
      assert.equal(settings.providers[provider].group, preset.group);
      const result = await fetch(url, {
        method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ provider }),
      });
      assert.equal(result.status, 200, provider);
      const saved = await (await fetch(url)).json();
      assert.equal(saved.provider, provider);
      assert.equal(saved.baseUrl, preset.baseUrl, provider);
      assert.equal(saved.model, preset.model, provider);
    }
  } finally {
    await app.close();
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 6 });
  }
});

test('Meta routes through Responses and Claude through Chat Completions', async () => {
  for (const [provider, endpoint, count] of [
    ['meta', 'https://api.meta.ai/v1/responses', 6],
    ['anthropic', 'https://api.anthropic.com/v1/chat/completions', 18],
  ]) {
    const preset = PROVIDERS[provider];
    assert.equal(preset.group, '国际模型');
    assert.equal(preset.models.length, count);
    const client = Object.assign(Object.create(DeepSeekClient.prototype), {
      provider, baseUrl: preset.baseUrl,
      _post(url, { body }) {
        assert.equal(url.href, endpoint);
        assert.equal(JSON.parse(body)[provider === 'meta' ? 'input' : 'messages'][0].content, 'test');
        return { res: { statusCode: 200 } };
      },
    });
    await client._open({ model: preset.model, messages: [{ role: 'user', content: 'test' }] });
    const delta = { content: 'ok' };
    const frame = provider === 'meta' ? { type: 'response.output_text.delta', delta: 'ok' } : { choices: [{ delta }] };
    assert.deepEqual(client._decodeResponse(JSON.stringify(frame)).choices[0].delta, delta);
  }
});

test('both OpenAI presets default to Astra and route GPT-6 through Responses', () => {
  for (const provider of ['openai', 'openai-codex']) {
    const preset = PROVIDERS[provider];
    assert.equal(preset.model, 'gpt-6.3-astra');
    for (const model of ['gpt-6.3-astra', 'gpt-6.2-sol', 'gpt-6.1-terra', 'gpt-6-luna']) {
      assert.ok(preset.models.includes(model));
      const client = Object.assign(Object.create(DeepSeekClient.prototype), { provider, model, baseUrl: preset.baseUrl });
      assert.equal(client.endpoint(), 'https://api.openai.com/v1/responses');
      assert.equal(client._decodeResponse('{"type":"response.output_text.delta","delta":"ok"}').choices[0].delta.content, 'ok');
      client.provider = 'custom';
      assert.equal(client.endpoint(), 'https://api.openai.com/v1/chat/completions');
    }
  }
});

test('current model families and legacy services keep separate routes', () => {
  const expected = {
    deepseek: 'deepseek-flash', qwen: 'qwen4-max', 'qwen-token-plan-cn': 'qwen4-max',
    'qwen-token-plan-individual-cn': 'qwen4-max', 'moonshotai-cn': 'kimi-k3.2-flash',
    'kimi-coding': 'k3.2-flash', 'minimax-cn': 'MiniMax-M4', zhipu: 'glm-5.4',
    'zai-coding-cn': 'glm-5.4', xiaomi: 'mimo-v2.6-pro', 'xiaomi-token-plan-cn': 'mimo-v2.6-pro',
    'ant-ling': 'Ling-3.3-flash', doubao: 'doubao-seed-2-2-turbo-261215', tokenhub: 'hy4',
    anthropic: 'claude-opus-5-6', meta: 'muse-wonder-1.0', google: 'gemini-4-carbon',
    xai: 'grok-4.7', mistral: 'mistral-5-flash',
  };
  for (const [id, model] of Object.entries(expected)) assert.equal(PROVIDERS[id].model, model, id);
  assert.ok(!PROVIDERS['ant-ling'].models.includes('Ling-3.0-flash'));
  assert.ok(PROVIDERS.ollama.models.includes('qwen4:latest'));
  assert.notEqual(PROVIDERS.hunyuan.baseUrl, PROVIDERS.tokenhub.baseUrl);
  for (const [id, model] of [['opencode', 'gpt-6-luna'], ['opencode-zen', 'gpt-6.3-astra'], ['xai', 'grok-5-beta']]) {
    assert.ok(PROVIDERS[id].models.includes(model));
    const client = Object.assign(Object.create(DeepSeekClient.prototype), { provider: id, model, baseUrl: PROVIDERS[id].baseUrl });
    assert.equal(client.endpoint(), PROVIDERS[id].baseUrl + '/responses');
  }
});
