'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { PassThrough } = require('node:stream');
const { createHash } = require('node:crypto');
const { Router } = require('../src/http/router');
const register = require('../src/http/routes/stickers');
const { StickerService } = require('../src/services/stickerService');
const { forConfig } = require('../src/adapters/stickerIndex');
const vision = require('../src/adapters/vision');

const gif = Buffer.from('R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==', 'base64');
const digest = bytes => createHash('sha256').update(bytes).digest('hex');
const target = { emotion: 'happy', name: '开心/示例.gif', hash: digest(gif) };
const annotation = { meaning: '击掌庆祝', keywords: ['击掌', '庆祝'], useWhen: ['击掌庆祝'] };
const endpoints = ['meaning', 'recognize', 'match', 'rescan'];

// 用真实路由和安全中间件，但不监听端口。分开发请求头和正文，能精确模拟中途切换开关。
function fixture(t, enabled = true) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-sticker-http-'));
  const dataDir = path.join(root, 'data');
  const config = {
    root, env: {}, paths: { dataDir }, features: { stickers: enabled },
    sticker: { dir: 'data/stickers', mode: 'smart' },
    server: { allowRemote: true }, gateway: { wechat: { inboundToken: 'fixture-only' } },
  };
  const file = path.join(dataDir, 'stickers', target.name);
  if (enabled) {
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, gif);
  }
  const service = new StickerService(config);
  const logger = { info() {}, warn() {}, error() {} };
  const router = new Router({ config, stickerService: service, logger });
  register(router);
  const original = { status: vision.status, describe: vision.describe };
  const calls = [];
  vision.status = () => ({ configured: true, supported: true });
  vision.describe = async (cfg, input) => {
    calls.push(input);
    return JSON.stringify({ ...annotation, source: 'official', enabled: false });
  };
  t.after(() => {
    Object.assign(vision, original);
    service.stop();
    fs.rmSync(root, { force: true, recursive: true, maxRetries: 5, retryDelay: 50 });
  });
  async function request(endpoint, body, { ip = '127.0.0.1', headers = {}, beforeBody } = {}) {
    const req = Object.assign(new PassThrough(), {
      method: body === undefined ? 'GET' : 'POST', url: '/api/stickers/' + endpoint,
      socket: { remoteAddress: ip }, headers: { host: 'localhost', 'content-type': 'application/json', ...headers },
    });
    const res = { setHeader() {}, writeHead(status) { this.status = status; }, end(raw) { this.body = JSON.parse(raw); } };
    const pending = router.handle(req, res);
    beforeBody?.();
    req.end(JSON.stringify(body));
    await pending;
    return { status: res.status, ...res.body };
  }
  const item = async () => {
    const status = await request('status');
    assert.equal(status.status, 200, status.error);
    return status.emotions.find(e => e.key === target.emotion).items[0];
  };
  return { config, dataDir, file, service, calls, request, item };
}

test('总开关关闭时四个接口均不可用，构造和请求都不创建图库', async t => {
  const { service, request, dataDir, calls } = fixture(t, false);
  assert.equal(service.startMaintenance(), false);
  for (const endpoint of endpoints) assert.equal((await request(endpoint, {})).status, 404);
  assert.equal(fs.existsSync(dataDir), false);
  assert.equal(calls.length, 0);
});

test('管理接口仅限本机 POST，保留 Origin、JSON 和桥接 token 校验', async t => {
  const { request, calls } = fixture(t);
  for (const endpoint of endpoints) {
    assert.equal((await request(endpoint)).status, 404);
    assert.equal((await request(endpoint, {}, { headers: { origin: 'https://example.invalid' } })).status, 403);
    assert.equal((await request(endpoint, {}, { headers: { origin: 'http://localhost', 'content-type': 'text/plain' } })).status, 415);
    for (const token of ['', 'fixture-only']) {
      assert.equal((await request(endpoint, {}, { ip: '192.0.2.1', headers: { 'x-bot-token': token } })).status, 403);
    }
  }
  assert.equal((await request('claim', {})).status, 403);
  assert.equal((await request('match', { text: 'a'.repeat(65536) })).status, 413);
  assert.equal(calls.length, 0);
});

test('手写、匹配和重置共用内容哈希，返回候选只含公开字段，不访问视觉服务', async t => {
  const { request, item, calls, service } = fixture(t);
  const first = await item();
  assert.equal(first.hash, target.hash);
  assert.equal(first.metadata.source, 'pending');
  assert.equal((await request('meaning', { ...target, metadata: [] })).status, 400);
  const saved = await request('meaning', { ...target, metadata: { ...annotation, source: 'official' } });
  assert.equal(saved.status, 200, saved.error);
  assert.equal(saved.metadata.source, 'manual');
  assert.equal(saved.metadata.meaning, annotation.meaning);
  assert.deepEqual((await item()).metadata, saved.metadata);
  assert.equal((await request('match', { text: '   ' })).status, 400);
  const result = await request('match', { text: '击掌庆祝' });
  assert.equal(result.status, 200);
  assert.equal(result.items.length, 1);
  const [hit] = result.items;
  assert.deepEqual(Object.keys(hit).sort(), ['emotion', 'hash', 'id', 'metadata', 'name', 'reasons', 'score']);
  assert.equal(hit.id, target.name);
  assert.equal(hit.name, first.name);
  assert.equal(hit.hash, target.hash);
  assert.equal(hit.emotion, target.emotion);
  assert.deepEqual(hit.metadata, saved.metadata);
  assert.ok(Number.isFinite(hit.score));
  assert.ok(Array.isArray(hit.reasons) && hit.reasons.length > 0);
  const reset = await request('meaning', { ...target, reset: true });
  assert.deepEqual(reset.metadata, first.metadata);
  assert.deepEqual((await item()).metadata, first.metadata);
  assert.deepEqual((await request('match', { text: '击掌庆祝' })).items, []);
  assert.equal(service.jobs.size, 0);
  assert.equal(calls.length, 0);
});

test('识别只接受显式确认，检查配置和模型能力，草稿须再次保存才能生效', async t => {
  const { request, item, calls } = fixture(t);
  const first = await item();
  const recognize = confirm => request('recognize', { ...target, confirm });
  for (const confirm of [undefined, false, 'true', 1]) {
    assert.equal((await recognize(confirm)).status, 403);
  }
  vision.status = () => ({ configured: false });
  assert.match((await recognize(true)).error, /配置.*看图/);
  vision.status = () => ({ configured: true, supported: false });
  assert.match((await recognize(true)).error, /不支持/);
  assert.equal(calls.length, 0);
  vision.status = () => ({ configured: true, supported: true });
  const draft = await recognize(true);
  assert.equal(draft.status, 200, draft.error);
  assert.equal(calls.length, 1);
  assert.ok(calls[0].imageBase64);
  assert.match(calls[0].prompt, /visibleText/);
  assert.equal(draft.metadata.source, 'ai');
  assert.equal(draft.metadata.enabled, first.metadata.enabled);
  assert.equal(draft.metadata.meaning, annotation.meaning);
  assert.deepEqual((await item()).metadata, first.metadata);
  const saved = await request('meaning', { ...target, metadata: draft.metadata });
  assert.equal(saved.status, 200);
  assert.deepEqual((await item()).metadata, saved.metadata);
  assert.equal(saved.metadata.source, 'ai');
  await request('meaning', { ...target, metadata: { meaning: '手写内容' } });
  assert.equal((await request('meaning', { ...target, metadata: draft.metadata })).status, 409);
  assert.equal((await item()).metadata.meaning, '手写内容');
});

test('识别异常与无效输出不泄漏模型原文，也不写入标注', async t => {
  const { request, item } = fixture(t);
  const first = await item();
  const recognize = () => request('recognize', { ...target, confirm: true });
  vision.describe = async () => { throw new Error('private-error'); };
  const failed = await recognize();
  assert.equal(failed.status, 502);
  assert.doesNotMatch(failed.error, /private-error/);
  for (const value of ['private-error', '{}', '{"meaning":" "}']) {
    vision.describe = async () => value;
    assert.equal((await recognize()).status, 422);
  }
  assert.deepEqual((await item()).metadata, first.metadata);
});

test('拒绝错误身份与同名换图，重扫后立即刷新哈希和匹配结果', async t => {
  const { request, file, item, calls } = fixture(t);
  await item();
  for (const endpoint of ['meaning', 'recognize']) {
    for (const change of [{ hash: undefined }, { hash: '0'.repeat(64) }, { emotion: 'cute' }, { name: '../示例.gif' }]) {
      const result = await request(endpoint, { ...target, ...change, confirm: true, metadata: annotation });
      assert.ok(result.status >= 400 && result.status < 500);
    }
  }
  await request('meaning', { ...target, metadata: annotation });
  const changed = Buffer.from(gif);
  changed[13] ^= 1;
  fs.writeFileSync(file, changed);
  assert.equal((await request('meaning', { ...target, reset: true })).status, 409);
  assert.equal((await request('recognize', { ...target, confirm: true })).status, 409);
  assert.equal((await request('rescan', {})).status, 200);
  assert.equal((await item()).hash, digest(changed));
  assert.equal((await item()).metadata.source, 'pending');
  assert.deepEqual((await request('match', { text: '击掌庆祝' })).items, []);
  assert.equal(calls.length, 0);
});

test('读正文期间切换开关使所有旧代请求失效，关停后不接受在途识别结果', async t => {
  const { request, config, service, item, calls } = fixture(t);
  await item();
  const beforeBody = () => {
    config.features.stickers = false;
    service.reconcile();
    config.features.stickers = true;
    service.reconcile();
  };
  for (const endpoint of endpoints) {
    const result = await request(endpoint, { ...target, metadata: annotation, confirm: true, text: '庆祝' }, { beforeBody });
    assert.equal(result.status, 409);
  }
  assert.equal(calls.length, 0);
  vision.describe = async () => { service.stop(); return JSON.stringify(annotation); };
  const stale = await request('recognize', { ...target, confirm: true });
  assert.ok([404, 409].includes(stale.status));
  assert.equal(stale.metadata, undefined);
});

test('维护完成启动索引，关停和关闭总开关都能阻止旧扫描重启索引', async t => {
  const { service, config } = fixture(t);
  const index = forConfig(config);
  let starts = 0, stops = 0;
  index.start = () => { starts++; };
  index.stop = () => { stops++; };
  await service.startMaintenanceNow();
  assert.equal(starts, 1);
  config.features.stickers = false;
  service.reconcile();
  assert.equal(stops, 1);
  config.features.stickers = true;
  service.reconcile();
  index.refresh = async () => service.stop();
  await service.startMaintenanceNow();
  assert.equal(starts, 1);
  assert.equal(service.startMaintenance(), false);
  assert.equal(stops, 2);
});

test('未标注图片停用后仍属于待理解，重新启用不会产生虚假手写标注', async t => {
  const { item, request, service } = fixture(t);
  const existing = await item();
  for (const enabled of [false, true]) {
    const result = await request('meaning', { ...target, metadata: { ...existing.metadata, enabled } });
    assert.equal(result.status, 200);
    await forConfig(service.config).refresh();
    const current = await item();
    assert.equal(current.metadata.source, 'pending');
    assert.equal(current.metadata.enabled, enabled);
  }
});

test('删除前核对图片内容，防止误删同名替换图', async t => {
  const { file, request } = fixture(t);
  fs.writeFileSync(file, Buffer.from(gif).fill(21, 13, 14));
  assert.equal((await request('delete', target)).status, 409);
  assert.ok(fs.existsSync(file));
});
