'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');

const { PROVIDERS, loadConfig } = require('../src/infra/config');
const { decideVisionPatch } = require('../src/services/settings');
const vision = require('../src/adapters/vision');

function tempRoot(settings) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-vision-'));
  fs.mkdirSync(path.join(dir, 'data'), { recursive: true });
  fs.writeFileSync(path.join(dir, 'config.json'), JSON.stringify({ server: { port: 0, openBrowser: false } }));
  if (settings) fs.writeFileSync(path.join(dir, 'data', 'settings.json'), JSON.stringify(settings));
  return dir;
}

function cleanup(dir) {
  fs.rmSync(dir, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 });
}

const ZHIPU = PROVIDERS.zhipu;

test('看图模型名不合法时拒绝保存', () => {
  assert.throws(
    () => decideVisionPatch({ preset: ZHIPU, nextModel: 'glm-4.7-flash', manualValue: '坏 名字' }),
    /看图模型名/
  );
});

test('跟随聊天模型时用同一家服务商的 Key，而不是智谱那把', () => {
  const dir = tempRoot({
    provider: 'deepseek',
    keys: { deepseek: 'ds-key-12345678', zhipu: 'zhipu-key-12345678' },
    visionAuto: true,
    visionModel: 'deepseek-flash',
    visionBaseUrl: 'https://api.deepseek.com',
  });
  const cfg = loadConfig({ root: dir, env: {} });
  assert.equal(vision.resolveKey(cfg), 'ds-key-12345678');
  cleanup(dir);
});

test('手动指定看图模型时仍然用看图 Key', () => {
  const dir = tempRoot({
    provider: 'deepseek',
    keys: { deepseek: 'ds-key-12345678' },
    visionApiKey: 'zhipu-vision-12345678',
    visionManual: true,
    visionModel: 'glm-4.6v-flash',
  });
  const cfg = loadConfig({ root: dir, env: {} });
  assert.equal(vision.resolveKey(cfg), 'zhipu-vision-12345678');
  cleanup(dir);
});

test('手动选了本服务商的看图模型，就用这家已有的 Key（不用再申请智谱的）', () => {
  const dir = tempRoot({
    provider: 'deepseek',
    keys: { deepseek: 'ds-key-12345678' },
    visionManual: true,
    visionModel: 'deepseek-flash',
  });
  const cfg = loadConfig({ root: dir, env: {} });
  assert.equal(vision.resolveKey(cfg), 'ds-key-12345678');
  assert.equal(vision.status(cfg).configured, true);
  cleanup(dir);
});

test('自动跟随：settings.json 里没有 provider 字段也要取到聊天那把 Key（否则测试报没填 API）', () => {
  // 现场就是这个形状：provider 只在 config.json，settings.json 只有 apiKey / keys
  const dir = tempRoot({
    keys: { deepseek: 'ds-key-abc123456' },
    baseUrl: 'https://api.deepseek.com',
    apiKey: 'ds-key-abc123456',
    model: 'deepseek-flash',
    visionModel: 'deepseek-flash',
    visionManual: false,
    visionAuto: true,
    visionBaseUrl: 'https://api.deepseek.com',
  });
  const cfg = loadConfig({ root: dir, env: {} });
  assert.equal(vision.resolveKey(cfg), 'ds-key-abc123456');
  assert.equal(vision.status(cfg).configured, true);
  assert.equal(vision.status(cfg).auto, true);
  cleanup(dir);
});

test('自定义看图接口：缺地址 / 缺模型 / 地址不合法都拒绝，不写半个配置', () => {
  assert.throws(
    () => decideVisionPatch({ preset: ZHIPU, nextModel: 'glm-4.7-flash', saved: {}, manualProvider: 'custom', manualValue: 'qwen2.5vl:7b' }),
    /接口地址/
  );
  assert.throws(
    () => decideVisionPatch({ preset: ZHIPU, nextModel: '', saved: {}, manualProvider: 'custom', manualValue: '', manualBaseUrl: 'https://api.example.com/v1' }),
    /模型名/
  );
  assert.throws(
    () => decideVisionPatch({ preset: ZHIPU, nextModel: 'x', saved: {}, manualProvider: 'custom', manualValue: 'mymodel', manualBaseUrl: 'ftp://example.com' }),
    /http/
  );
});

test('自定义看图接口：只改模型时沿用已经存下的地址', () => {
  const patch = decideVisionPatch({
    preset: ZHIPU,
    nextModel: 'glm-4.7-flash',
    saved: { visionProvider: 'custom', visionBaseUrl: 'https://relay.example.com/v1' },
    manualProvider: 'custom',
    manualValue: 'gpt-4o-mini',
  });
  assert.equal(patch.visionBaseUrl, 'https://relay.example.com/v1');
});

test('自定义接口和聊天同一地址时复用聊天那把 Key（不用把密钥存两遍）', () => {
  const dir = tempRoot({
    provider: 'deepseek',
    keys: { deepseek: 'ds-key-12345678' },
    visionProvider: 'custom',
    visionManual: true,
    visionAuto: false,
    visionModel: 'deepseek-flash',
    visionBaseUrl: 'https://api.deepseek.com/',
  });
  const cfg = loadConfig({ root: dir, env: {} });
  assert.equal(vision.resolveKey(cfg), 'ds-key-12345678');
  assert.equal(vision.status(cfg).configured, true);
  assert.equal(vision.status(cfg).custom, true);
  cleanup(dir);
});

test('自定义接口换到别家地址时不借用聊天 Key（避免把 Key 发给陌生地址）', () => {
  const dir = tempRoot({
    provider: 'deepseek',
    keys: { deepseek: 'ds-key-12345678' },
    visionProvider: 'custom',
    visionManual: true,
    visionAuto: false,
    visionModel: 'glm-4.6v-flash',
    visionBaseUrl: 'https://api.example.com/v1',
  });
  const cfg = loadConfig({ root: dir, env: {} });
  assert.equal(vision.resolveKey(cfg), '');
  assert.equal(vision.status(cfg).configured, false);
  cleanup(dir);
});

/* ---------------- 看图接口的失败提示 ---------------- */

test('本机 / 内网的看图服务（Ollama 等）没有 Key 也能测通，云端没 Key 仍然要报错', async () => {
  let authHeader = 'unset';
  const server = http.createServer((req, res) => {
    authHeader = req.headers.authorization || '';
    req.resume();
    req.on('end', () => {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ choices: [{ message: { content: '蓝色' } }] }));
    });
  });
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  const baseUrl = `http://127.0.0.1:${server.address().port}/v1`;
  try {
    const text = await vision.describe(
      { vision: { model: 'qwen2.5vl:7b', baseUrl, timeoutMs: 4000 } },
      { imageBase64: vision.TEST_IMAGE, mime: 'image/png', prompt: '什么颜色？' }
    );
    assert.equal(text, '蓝色');
    assert.equal(authHeader, '', '本地服务不该带 Authorization');
    const st = vision.status({ vision: { model: 'qwen2.5vl:7b', baseUrl } });
    assert.equal(st.configured, true, '本地地址没有 Key 也算已配置');

    // 云端地址还是必须给 Key
    await assert.rejects(
      vision.describe(
        { vision: { model: 'glm-4.6v-flash', baseUrl: 'https://open.bigmodel.cn/api/paas/v4' } },
        { imageBase64: vision.TEST_IMAGE, mime: 'image/png' }
      ),
      /看图没有 Key/
    );
  } finally {
    await new Promise((r) => server.close(r));
  }
});

// ── OpenCode Go：看图请求要自报身份 + 会话号 ───────────────────────────────
// 真实故障：provider=opencode、Key 也对，图画得也对，但看图一直失败。
//   不带 UA     → Cloudflare 403（error code 1010）
//   缺会话头    → HTTP 400 "Request is missing x-opencode-session"
// 聊天链路 client.js 有这两个头，看图骨架漏了；这里钉住规则，别再漏。

test('opencode.ai 的看图请求带 UA + x-opencode-session，其它服务商一个头都不加', () => {
  const url = 'https://opencode.ai/inference/go/openai/v1/chat/completions';
  const oc = vision.requestHeaders(url, { Authorization: 'Bearer oc_sk_test' });
  assert.match(oc['User-Agent'], /^whale-girl\//, '不带 UA 会被 Cloudflare 拦成 403');
  assert.match(oc['x-opencode-session'], /^whale-girl-[0-9a-f]{24}$/, '缺会话头会回 400 MissingSessionID');
  assert.equal(oc.Authorization, 'Bearer oc_sk_test', '不能把 Key 弄丢');
  assert.equal(vision.requestHeaders(url, {})['x-opencode-session'], oc['x-opencode-session'], '会话号要稳定（网关按它路由/缓存）');

  for (const other of [
    'https://api.deepseek.com/chat/completions',
    'https://open.bigmodel.cn/api/paas/v4/chat/completions',
    'https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions',
    'http://127.0.0.1:11434/v1/chat/completions',
    'https://opencode.ai.evil.example/v1/chat/completions',
  ]) {
    const h = vision.requestHeaders(other, { Authorization: 'Bearer x' });
    assert.equal(h['x-opencode-session'], undefined, other + ' 不该带会话头');
    assert.equal(h['User-Agent'], undefined, other + ' 不该被改 UA');
    assert.equal(h.Authorization, 'Bearer x', other + ' 原有头要保留');
  }
});

test('本机 / 内网看图服务收不到 opencode 的会话头（别把本地服务搞坏）', async () => {
  let seen = null;
  const server = http.createServer((req, res) => {
    seen = req.headers;
    req.resume();
    req.on('end', () => {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ choices: [{ message: { content: '蓝色' } }] }));
    });
  });
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  const baseUrl = `http://127.0.0.1:${server.address().port}/v1`;
  try {
    const text = await vision.describe(
      { vision: { model: 'qwen2.5vl:7b', baseUrl, timeoutMs: 4000 } },
      { imageBase64: vision.TEST_IMAGE, mime: 'image/png', prompt: '什么颜色？' }
    );
    assert.equal(text, '蓝色');
    assert.equal(seen['x-opencode-session'], undefined);
  } finally {
    await new Promise((r) => server.close(r));
  }
});
