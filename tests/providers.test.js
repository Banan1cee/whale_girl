'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');

const { loadConfig, resolveRuntime, isLocalUrl, PROVIDERS } = require('../src/infra/config');
const { DeepSeekClient } = require('../src/llm/client');

function tempRoot(configPatch = {}) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-provider-'));
  fs.writeFileSync(path.join(root, 'config.json'), JSON.stringify(configPatch));
  return root;
}

function clientFor(root) {
  const config = loadConfig({ root, env: {} });
  return new DeepSeekClient({ config, logger: null });
}

function startFake(handler) {
  const server = http.createServer(handler);
  return new Promise((resolve) => {
    server.listen(0, '127.0.0.1', () => {
      resolve({
        url: `http://127.0.0.1:${server.address().port}`,
        close: () => new Promise((r) => server.close(r)),
      });
    });
  });
}

test('预设列表齐全，本地免 Key 规则清晰', () => {
  for (const key of ['deepseek', 'zhipu', 'siliconflow', 'qwen', 'doubao', 'ollama', 'custom']) {
    assert.ok(PROVIDERS[key], '缺少预设 ' + key);
    assert.ok(PROVIDERS[key].label);
  }
  assert.equal(PROVIDERS.ollama.needsKey, false);
  assert.equal(PROVIDERS.zhipu.needsKey, true);
});

test('isLocalUrl 能识别本机 / 内网地址', () => {
  assert.equal(isLocalUrl('http://127.0.0.1:11434/v1'), true);
  assert.equal(isLocalUrl('http://localhost:1234/v1'), true);
  assert.equal(isLocalUrl('http://192.168.1.8:8080/v1'), true);
  assert.equal(isLocalUrl('https://api.deepseek.com'), false);
  assert.equal(isLocalUrl(''), false);
});

test('各家预设标出能看图的聊天模型（按官方文档，别瞎标）', () => {
  assert.ok(PROVIDERS.deepseek.visionModels.includes('deepseek-flash'), 'DeepSeek 文档里 flash 的 Vision 是 ✓');
  assert.ok(!PROVIDERS.deepseek.visionModels.includes('deepseek-v4-pro'), 'V4 Pro 明确不支持图片输入');
  assert.ok(PROVIDERS.qwen.visionModels.includes('qwen3.8-max'), '百炼「视觉理解」里有 qwen3.8-max');
  assert.ok(PROVIDERS.qwen.visionModels.includes('qwen3.7-plus'), '百炼「视觉理解」里有 qwen3.7-plus');
  assert.ok(PROVIDERS.qwen.visionModels.includes('qwen3.8-flash'), '百炼当前文档将 qwen3.8-flash 列为多模态模型');
  assert.ok(PROVIDERS.qwen.visionModels.includes('qwen3.7-flash'), 'qwen3.7-flash 同样使用多模态接口');
  assert.ok(PROVIDERS.siliconflow.visionModels.includes('Qwen/Qwen3.8-27B'), '官方模型页写明是原生视觉语言模型');
  assert.ok(PROVIDERS.opencode.visionModels.includes('kimi-k3.1-pro'), 'Kimi K3.1 Pro 支持视觉输入');
  assert.ok(PROVIDERS.doubao.visionModels.includes('doubao-seed-1-8-251228'), '豆包 Seed 1.8 支持多模态理解');
  assert.ok(PROVIDERS.doubao.visionModels.includes('doubao-seed-1-6-vision-250815'), '豆包 1.6 视觉模型也能看图');
  assert.equal(PROVIDERS.doubao.baseUrl, 'https://ark.cn-beijing.volces.com/api/v3');
});

test('Ollama 预设：不需要 Key，也不算演示模式', () => {
  const root = tempRoot({ provider: 'ollama' });
  const client = clientFor(root);
  assert.equal(client.provider, 'ollama');
  assert.equal(client.baseUrl, 'http://127.0.0.1:11434/v1');
  assert.equal(client.model, 'qwen3:8b');
  assert.equal(client.needsKey, false);
  assert.equal(client.isMock, false);
  fs.rmSync(root, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 });
});

test('Ollama 请求不带 Authorization，能正常拿到回复', async () => {
  let seenHeaders = null;
  let seenBody = null;
  const fake = await startFake((req, res) => {
    let body = '';
    req.on('data', (c) => (body += c));
    req.on('end', () => {
      seenHeaders = req.headers;
      seenBody = JSON.parse(body);
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ choices: [{ message: { content: '咕噜~' } }] }));
    });
  });
  // 用 settings.json 把地址指向假服务（模拟真实的 Ollama 端口）
  const root = tempRoot({ provider: 'ollama' });
  fs.mkdirSync(path.join(root, 'data'), { recursive: true });
  fs.writeFileSync(
    path.join(root, 'data', 'settings.json'),
    JSON.stringify({ provider: 'ollama', baseUrl: fake.url, model: 'qwen2.5:7b' })
  );
  const client = clientFor(root);
  assert.equal(client.isMock, false);
  const text = await client.complete({ system: 's', turns: [{ role: 'user', content: '在吗' }] });
  assert.equal(text, '咕噜~');
  assert.equal(seenHeaders.authorization, undefined);
  assert.equal(seenBody.model, 'qwen2.5:7b');
  await fake.close();
  fs.rmSync(root, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 });
});

test('自定义服务指向本机地址时自动免 Key', () => {
  const root = tempRoot({
    provider: 'custom',
    llm: { baseUrl: 'http://127.0.0.1:8080/v1', model: 'my-model' },
  });
  const rt = resolveRuntime(loadConfig({ root, env: {} }));
  assert.equal(rt.needsKey, false);
  assert.equal(rt.mock, false);
  assert.equal(rt.model, 'my-model');
  fs.rmSync(root, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 });
});

test('主服务商 Key 失效时，自动切到存过 Key 的备用服务商', () => {
  const { loadSettings, saveSettings } = require('../src/infra/config');
  const root = tempRoot();
  // 注意：loadConfig 收的是 { root, env }，以前这里写成 loadConfig(root, {})，
  // 结果 root 落到真实项目目录，跑一次测试就把用户的 data/settings.json 覆盖成 sk-dead
  const config = loadConfig({ root, env: {} });
  saveSettings(config, { provider: 'deepseek', apiKey: 'sk-dead', model: 'deepseek-chat', keys: { deepseek: 'sk-dead', zhipu: 'zk-alive' } });
  const llm = new DeepSeekClient({ config, logger: null });
  assert.equal(llm.provider, 'deepseek');
  const switched = llm.switchFallback();
  assert.ok(switched, '应该切到备用');
  assert.equal(llm.provider, 'zhipu');
  assert.ok(llm.apiKey, '切过去之后要有能用的 Key');
  assert.equal(loadSettings(config).provider, 'zhipu');
  // 再切一次不该原地打转
  assert.equal(llm.switchFallback().to, 'deepseek');
});
