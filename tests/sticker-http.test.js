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
    const res = { setHeader() {}, writeHead(status) { this.status = status; }, end(raw) { this.body = Buffer.isBuffer(raw) ? { bytes: raw } : JSON.parse(raw); } };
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

test('带微信尾标的本地 GIF 可识别，只发送图像，原文件和内容指纹不变', async t => {
  const { request, item, file, calls } = fixture(t);
  const tagged = Buffer.concat([gif, Buffer.from('wx' + 'id_' + 'a'.repeat(14))]);
  fs.writeFileSync(file, tagged);
  const row = await item();
  assert.equal(row.hash, digest(tagged));
  assert.equal(row.metadata.source, 'pending');
  const identity = { ...target, hash: row.hash, pendingOnly: true };
  assert.equal((await request('recognize', identity)).status, 403);
  assert.equal(calls.length, 0);
  const result = await request('recognize', { ...identity, confirm: true });
  assert.equal(result.status, 200, result.error);
  assert.equal(calls.length, 1);
  assert.deepEqual(Buffer.from(calls[0].imageBase64, 'base64'), gif);
  assert.equal((await request('meaning', { ...identity, metadata: result.metadata })).status, 200);
  assert.equal((await item()).metadata.source, 'ai');
  assert.deepEqual(fs.readFileSync(file), tagged);
});

test('GIF 尾部有未知内容或缺少结束符时仍拒绝识别', async t => {
  const { request, item, file, calls } = fixture(t);
  for (const bytes of [
    Buffer.concat([gif, Buffer.from('unexpected')]),
    Buffer.concat([gif.subarray(0, -1), Buffer.from('wx' + 'id_' + 'b'.repeat(14))]),
  ]) {
    fs.writeFileSync(file, bytes);
    await request('rescan', {});
    assert.equal((await item()).hash, undefined);
    const result = await request('recognize', { ...target, hash: digest(bytes), confirm: true });
    assert.notEqual(result.status, 200);
  }
  assert.equal(calls.length, 0);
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

test('删除前核对图片内容，防止误删同名替换图', async t => {
  const { file, request } = fixture(t);
  fs.writeFileSync(file, Buffer.from(gif).fill(21, 13, 14));
  assert.equal((await request('delete', target)).status, 409);
  assert.ok(fs.existsSync(file));
});

const info = { id: 'high-five', name: '击掌', category: '庆祝', author: '测试作者', version: '1.0.0',
  description: '测试图片', license: '仅供测试' };
async function makePack(t, overrides = {}) {
  const { request, item } = fixture(t);
  await item();
  const selection = { ...info, ...overrides, items: [{ ...target, id: target.name }] };
  assert.equal((await request('packs/export', selection)).status, 400);
  await request('meaning', { ...target, metadata: { ...annotation, visibleText: ['HIGH FIVE'] } });
  const result = await request('packs/export', selection);
  assert.equal(result.status, 200, result.error);
  assert.equal(result.filename, 'high-five-' + selection.version + '.zip');
  return result.data;
}

test('损坏包隔离并可移除，管理接口要求本机和总开关', async t => {
  const { request, config, dataDir } = fixture(t);
  const dir = path.join(dataDir, 'sticker-packs');
  fs.mkdirSync(dir);
  fs.writeFileSync(path.join(dir, 'empty.zip'), '');
  await request('rescan', {});
  assert.equal((await request('packs/list', {})).items[0].damaged, true);
  assert.equal((await request('packs/uninstall', { id: 'empty', confirm: true })).status, 200);
  assert.equal((await request('packs/list', {}, { ip: '192.0.2.1' })).status, 403);
  config.features.stickers = false;
  assert.equal((await request('packs/catalog', {})).status, 404);
});

test('市场下载绑定目录版本、摘要和预览，拒绝损坏文件和在途开关变更', async t => {
  const data = Buffer.from(await makePack(t), 'base64');
  const { request, service, config } = fixture(t);
  const pkg = { path: 'sticker-packs/high-five-1.0.0.zip', bytes: data.length, sha256: digest(data) };
  const item = { ...info, format: 'whale-sticker-pack/1', imageCount: 1, animatedCount: 1,
    vectorVersion: 1, dictionaryVersion: 1, package: pkg };
  const source = { id: info.id, version: info.version };
  let interrupt = false;
  let downloads = 0;
  t.mock.method(global, 'fetch', async (url, opts) => {
    assert.equal(opts.redirect, 'error');
    const root = 'https://raw.githubusercontent.com/Muzi0336/WG-plugins/main/';
    if (interrupt) {
      config.features.stickers = false;
      service.reconcile();
      config.features.stickers = true;
      service.reconcile();
    }
    if (url === root + 'index-stickers.json') {
      return Response.json({ format: 'whale-sticker-catalog/1', items: [item] });
    }
    downloads++;
    assert.equal(url, root + pkg.path);
    return new Response(data);
  });
  assert.equal((await request('packs/catalog', {})).items.length, 1);
  const preview = await request('packs/preview', source);
  assert.equal(preview.sha256, pkg.sha256);
  const install = () => request('packs/install', { ...source, sha256: preview.sha256, confirm: true });
  pkg.sha256 = '0'.repeat(64);
  assert.equal((await install()).status, 409);
  pkg.sha256 = digest(data);
  interrupt = true;
  assert.equal((await install()).status, 409);
  assert.deepEqual((await request('packs/list', {})).items, []);
  interrupt = false;
  assert.equal((await install()).status, 200);
  assert.equal(downloads, 1);
});

test('手工移走包后不再暂存或发送旧图', async t => {
  const { request, dataDir, config, service, file } = fixture(t);
  fs.unlinkSync(file);
  await request('packs/install', { data: await makePack(t), confirm: true });
  const msg = { platform: 'wechat', chatId: 'test', text: '击掌庆祝' };
  const [choice] = require('../src/adapters/stickerMeanings').choices(config, msg);
  fs.unlinkSync(path.join(dataDir, 'sticker-packs', info.id + '.zip'));
  assert.equal(service.plan(msg, choice.code, choice), null);
  assert.equal(service.jobs.size, 0);
  await request('rescan', {});
  assert.deepEqual((await request('packs/list', {})).items, []);
});

test('最近发图与补发原图仅限本机，只接受原记录和尝试 ID，重复提交仅有一次排队', async t => {
  const {service, request, file} = fixture(t);
  service.account = () => 'my-account';
  const id = service.enqueueImage(file,'文件传输助手',null,'filehelper').id;
  service.claim(id);
  service.ack(id,'failed','do-not-render',{phase:'open',reason:'open_failed',
    attachmentStarted:false,submitAttempted:false,draftMayRemain:false});
  const input = {id,attemptId:id};
  for (const [route, body] of [['recent', undefined], ['retry', input]]) {
    assert.equal((await request(route, body, {ip:'203.0.113.1'})).status,403);
    assert.equal((await request(route, body, {headers:{origin:'https://malicious.example'}})).status,403);
  }
  const recent = await request('recent');
  assert.equal(recent.status,200);
  assert.equal(recent.items[0].canRetry,true);
  assert.doesNotMatch(JSON.stringify(recent),/do-not-render|pluginHash|imageHash|\.gif|my-account|filehelper/);
  for (const body of [{...input,chatUsername:'wrong'}, {...input,path:file}, {id}, {attemptId:id}]) {
    assert.equal((await request('retry',body)).status,400);
  }
  const responses = await Promise.all([request('retry',input),request('retry',input)]);
  assert.deepEqual(responses.map(item=>item.status).sort(),[202,409]);
  const accepted = responses.find(r=>r.status===202);
  assert.equal(accepted.item.status,'queued');
  assert.equal(service.pending().length,1);
  const queued = (await request('recent')).items[0];
  assert.equal(queued.attemptId,accepted.item.id);
  assert.equal(queued.canRetry,false);
});

test('图包暂存物已清理时重新提取同一资源，停用或移除原包后不能替换图片', async t => {
  const { request, config, service, file, dataDir } = fixture(t);
  service.account = () => 'my-account';
  fs.unlinkSync(file);
  await request('packs/install', { data: await makePack(t), confirm: true });
  const msg = { platform:'wechat', chatId:'filehelper', text:'击掌庆祝' };
  const [choice] = require('../src/adapters/stickerMeanings').choices(config, msg);
  function failImage() {
    const orig = service.plan(msg, choice.code, choice);
    service.claim(orig.id);
    service.ack(orig.id,'failed','',{phase:'open',reason:'open_failed',
      attachmentStarted:false,submitAttempted:false,draftMayRemain:false});
    assert.equal(fs.existsSync(orig.path), false);
    return orig;
  }
  const orig = failImage();
  const reserve = service.history.reserve;
  service.history.reserve = () => { throw new Error('fixture'); };
  assert.throws(() => service.retryImage(orig.id,orig.id), {statusCode:503});
  assert.deepEqual(fs.readdirSync(path.dirname(orig.path)), []);
  service.history.reserve = reserve;
  const attempt = service.retryImage(orig.id,orig.id);
  const child = service.claim(attempt.id);
  assert.notEqual(child.path,orig.path);
  assert.equal(digest(fs.readFileSync(child.path)),choice.hash);
  service.ack(attempt.id,'confirmed');
  assert.equal(fs.existsSync(child.path),false);
  const other = failImage();
  fs.unlinkSync(path.join(dataDir,'sticker-packs',info.id+'.zip'));
  assert.equal(service.recentDeliveries().items.find(r => r.id === other.id).blocked, 'image_unavailable');
  assert.throws(()=>service.retryImage(other.id,other.id));
  assert.equal(service.pending().length,0);
});

test('图包补发冷启动无需先打开图库，领取前移除图包会阻止暂存物被发送', async t => {
  const { request, config, service, file, dataDir } = fixture(t);
  service.account = () => 'my-account';
  fs.unlinkSync(file);
  await request('packs/install',{data:await makePack(t), confirm:true});
  const msg = {platform:'wechat',chatId:'filehelper',text:'击掌庆祝'};
  const [choice] = require('../src/adapters/stickerMeanings').choices(config,msg);
  const orig = service.plan(msg,choice.code,choice);
  service.claim(orig.id);
  service.ack(orig.id,'failed','',{phase:'open',reason:'open_failed',
    attachmentStarted:false,submitAttempted:false,draftMayRemain:false});
  await service.stop();
  require('../src/adapters/stickerIndex').resetIndexes();
  const restart = new StickerService(config, {account:()=> 'my-account'});
  t.after(()=>restart.stop());
  const retry = restart.retryImage(orig.id,orig.id);
  fs.unlinkSync(path.join(dataDir,'sticker-packs',info.id+'.zip'));
  assert.throws(()=>restart.claim(retry.id));
  assert.deepEqual(restart.pending(),[]);
  assert.equal(fs.existsSync(restart.jobs.get(retry.id).path),false);
});
