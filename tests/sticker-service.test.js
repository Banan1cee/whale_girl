'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const http = require('node:http');
const stickers = require('../src/adapters/stickers');
const { StickerService } = require('../src/services/stickerService');
const { startServer } = require('../server');
const { loadConfig } = require('../src/infra/config');
const GIF = Buffer.from('R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==', 'base64');
function fixture(t, on = true) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-sticker-fix-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true, maxRetries: 8, retryDelay: 80 }));
  const cfg = loadConfig({ root, env: {} });
  cfg.root = root;
  cfg.features.stickers = on;
  cfg.sticker.mode = 'category';
  cfg.sticker.chances = { cute: 1, angry: 1, happy: 1 };
  return { root, cfg };
}
function upload(cfg, root, emotion = 'other', name = '动画.gif', bytes = GIF) {
  return stickers.upload(cfg, root, emotion, [{ name, data: bytes.toString('base64') }]);
}
/** 收集日志行，断言「有没有说、说了什么」，不依赖真实 logger */

test('上传拒绝伪装/超限/路径穿越/未知情绪；无有效批次不落盘', (t) => {
  const { root, cfg } = fixture(t);
  for (const [emotion, files] of [
    ['constructor', [{ name: 'a.gif', data: GIF.toString('base64') }]],
    ['other', [{ name: '../config.json', data: GIF.toString('base64') }]],
    ['other', [{ name: 'a.png', data: GIF.toString('base64') }]],
    ['other', [{ name: 'a.gif', data: Buffer.from('not image').toString('base64') }]],
    ['other', [{ name: 'a.gif', data: '####' }]],
    ['other', [{ name: 'a.gif', data: Buffer.alloc(stickers.MAX_FILE_BYTES + 1).toString('base64') }]],
    ['other', new Array(stickers.MAX_UPLOAD_FILES + 1).fill({ name: 'a.gif', data: GIF.toString('base64') })],
    ['other', [{ name: 'ok.gif', data: GIF.toString('base64') }, { name: 'bad.exe', data: '' }]],
  ]) assert.throws(() => stickers.upload(cfg, root, emotion, files));
  assert.equal(fs.existsSync(path.join(root, 'data/stickers')), false);
  cfg.features.stickers = false;
  assert.throws(() => upload(cfg, root), { statusCode: 404 });
});

test('插件图片复制到宿主附件区，按同一目标和内容去重并可查询真实回执', (t) => {
  const { root, cfg } = fixture(t);
  const source = path.join(root, 'source.gif');
  fs.writeFileSync(source, GIF);
  const service = new StickerService(cfg);
  service.pluginAllowed = () => true;
  const attribution = {
    pluginId: 'xmding', pluginHash: 'hash', pluginEpoch: 'epoch',
    pluginAuthRevision: 'auth', pluginCall: 'message.sendImage@1',
  };
  const first = service.enqueueFile(source, 'wxid_fixture', '文件传输助手', attribution);
  const second = service.enqueueFile(source, 'wxid_fixture', '文件传输助手', attribution);
  assert.equal(first.chat, '文件传输助手');
  assert.equal(first.chatUsername, 'wxid_fixture');
  assert.equal(second.id, first.id);
  assert.match(path.basename(first.path), /^[a-f0-9]{64}\.gif$/);
  assert.deepEqual(fs.readFileSync(first.path), GIF);
  assert.equal(service.claim(first.id).status, 'sending');
  assert.equal(service.ack(first.id, 'confirmed').status, 'confirmed');
  assert.equal(service.jobs.get(first.id).pluginId, 'xmding');
});

for (const [folder, emotion] of [['梗Wiki', 'x:梗Wiki'], ['.plugin-outbox', 'x:plugin-image']]) {
  test(folder + ' 远程图片缓存按会话 ID 去重并受同一领取校验', (t) => {
    const { root, cfg } = fixture(t);
    const dir = path.join(stickers.stickerDir(cfg, root), folder);
    fs.mkdirSync(dir, { recursive: true });
    const file = path.join(dir, 'remote.gif');
    fs.writeFileSync(file, GIF);
    const service = new StickerService(cfg);
    const job = service.enqueueImage(file, '文件传输助手', null, 'peer-a');
    assert.equal(job.chatUsername, 'peer-a');
    const sameName = service.enqueueImage(file, '文件传输助手', null, 'peer-b');
    assert.notEqual(job.id, sameName.id);
    assert.equal(service.enqueueImage(file, '改名', null, 'peer-a').id, job.id);
    assert.equal(job.path, file);
    assert.equal(job.emotion, emotion);
    assert.equal(service.claim(job.id).status, 'sending');
    assert.equal(service.ack(job.id, 'confirmed').status, 'confirmed');
  });
}

test('预留任务取消必须匹配代次和会话，不能取消已领取任务', (t) => {
  const { root, cfg } = fixture(t);
  upload(cfg, root);
  const service = new StickerService(cfg, { rng: () => 0 });
  const job = service.plan({ platform: 'wechat', chatId: 'peer-test', chatType: 'private' }, '开心');
  for (const [generation, chat] of [['', 'peer-test'], ['old-generation', 'peer-test'], [job.generation, 'other-peer']]) {
    assert.throws(() => service.cancelReserved(job.id, generation, chat), { statusCode: 409 });
    assert.equal(service.jobs.get(job.id).status, 'reserved');
  }
  service.claim(job.id);
  assert.throws(() => service.cancelReserved(job.id, job.generation, 'peer-test'), { statusCode: 409 });
  assert.equal(service.jobs.get(job.id).status, 'sending');
});

async function live(t, existingRoot) {
  const root = existingRoot || fixture(t, false).root;
  if (!existingRoot) fs.writeFileSync(path.join(root, 'config.json'), JSON.stringify({ server: { port: 0, openBrowser: false }, watchConfig: false,
    sticker: { mode: 'category' },
    persona: { ownerName: '测试主人', master: { wxids: ['wxid-master'] } },
    gateway: { wechat: { enabled: true, inboundToken: 'sticker-test-token' } } }));
  const inst = await startServer({ root, env: { WHALE_LOG_FILE: '', WHALE_TEST_NO_SHELL: '1' }, port: 0, openBrowser: false });
  t.after(() => inst.close());
  async function request(route, body, token) {
    const response = await fetch(inst.url + route, { method: body === undefined ? 'GET' : 'POST',
      headers: { 'content-type': 'application/json', ...(token ? { 'x-bot-token': token } : {}) },
      body: body === undefined ? undefined : JSON.stringify(body) });
    return { status: response.status, body: await response.json() };
  }
  const toggle = (value) => request('/api/features', { key: 'stickers', value });
  return { root, inst, request, toggle };
}

test('HTTP：取消预留任务需要桥接 token、正确代次和精确会话', async (t) => {
  const { root, inst, request, toggle } = await live(t);
  await toggle('true');
  upload(inst.runtime.config, root);
  const service = inst.runtime.stickerService;
  const job = service.plan({ platform: 'wechat', chatId: 'cancel-peer', chatType: 'private' }, '开心');
  const payload = { id: job.id, generation: job.generation, chatUsername: job.chatUsername };
  assert.equal((await request('/api/stickers/cancel', payload, 'wrong-token')).status, 403);
  assert.equal((await request('/api/stickers/cancel', { ...payload, generation: 'old' }, 'sticker-test-token')).status, 409);
  assert.equal((await request('/api/stickers/cancel', { ...payload, chatUsername: 'other-peer' }, 'sticker-test-token')).status, 409);
  assert.equal((await request('/api/stickers/cancel', payload, 'sticker-test-token')).body.item.status, 'cancelled');
  assert.equal((await request('/api/stickers/cancel', payload, 'sticker-test-token')).status, 200);
  const next = service.plan({ platform: 'wechat', chatId: 'cancel-peer', chatType: 'private' }, '开心');
  service.claim(next.id);
  assert.equal((await request('/api/stickers/cancel', { ...payload, id: next.id }, 'sticker-test-token')).status, 409);
});

test('HTTP：上传请求尚在读取时关闭总闸，不允许存图或悄悄重排队', async (t) => {
  const { root, inst, request, toggle } = await live(t);
  await toggle(true);
  const body = JSON.stringify({ emotion: 'other', files: [{ name: 'a.gif', data: GIF.toString('base64') }] });
  let finish;
  const result = new Promise((resolve, reject) => {
    const req = http.request(inst.url + '/api/stickers/upload', { method: 'POST', headers: {
      'content-type': 'application/json', 'content-length': Buffer.byteLength(body),
    } }, (res) => { res.resume(); res.on('end', () => resolve(res.statusCode)); });
    req.on('error', reject);
    finish = () => req.end(body.slice(1));
    req.write(body.slice(0, 1));
  });
  await toggle(false);
  finish();
  assert.equal(await result, 404);
  assert.deepEqual(stickers.listImages(path.join(root, 'data/stickers')), []);
});

test('目录链接不能把上传和挑图重定向到表情包库外', (t) => {
  const { root, cfg } = fixture(t);
  const outside = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-sticker-outside-'));
  t.after(() => fs.rmSync(outside, { recursive: true, force: true }));
  fs.mkdirSync(path.join(root, 'data/stickers'), { recursive: true });
  const dir = stickers.stickerDir(cfg, root);
  try { fs.symlinkSync(outside, path.join(dir, '开心'), process.platform === 'win32' ? 'junction' : 'dir'); }
  catch (err) { if (['EPERM', 'EACCES'].includes(err.code)) { t.skip('无创建链接权限'); return; } throw err; }
  assert.throws(() => upload(cfg, root));
  fs.writeFileSync(path.join(outside, 'x.gif'), GIF);
  assert.deepEqual(stickers.categoryImages(dir, 'happy'), []);
});

test('HTTP：缩略图只回传表情包目录里的真图，越界/未知情绪一律 404', async (t) => {
  const { inst, request, toggle } = await live(t);
  await toggle(true);
  const up = await request('/api/stickers/upload', { emotion: 'other', files: [{ name: 'a.gif', data: GIF.toString('base64') }] });
  const name = up.body.uploaded[0].name;
  const ok = await fetch(`${inst.url}/api/stickers/image?emotion=other&name=${encodeURIComponent(name)}`);
  assert.equal(ok.status, 200);
  assert.equal(ok.headers.get('content-type'), 'image/gif');
  for (const query of ['emotion=other&name=../config.json', 'emotion=../x&name=a.gif', 'emotion=other&name=', 'emotion=nope&name=a.gif']) {
    const r = await fetch(`${inst.url}/api/stickers/image?${query}`);
    assert.equal(r.status, 404, query);
  }
});

test('HTTP：可以删掉单张表情包；越界和未知情绪删不掉；能打开文件夹', async (t) => {
  const { root, request, toggle } = await live(t);
  await toggle(true);
  const up = await request('/api/stickers/upload', { emotion: 'other', files: [{ name: 'a.gif', data: GIF.toString('base64') }] });
  const name = up.body.uploaded[0].name;
  const file = path.join(root, 'data/stickers/开心', name);
  assert.ok(fs.existsSync(file));
  assert.equal((await request('/api/stickers/delete', { emotion: 'other', name: '../config.json' })).status, 404);
  assert.equal((await request('/api/stickers/delete', { emotion: 'nope', name })).status, 404);
  assert.equal((await request('/api/stickers/delete', { emotion: 'other', name })).status, 200);
  assert.equal(fs.existsSync(file), false, '文件要被真删掉');
  assert.equal((await request('/api/stickers/delete', { emotion: 'other', name })).status, 404, '重复删要 404');
  const folder = await request('/api/stickers/open-folder', {});
  assert.equal(folder.status, 200);
  assert.ok(folder.body.dir.endsWith('stickers'));
});

test('普通配图按账号和会话 ID 预留，同名时回执各自独立', t => {
  const { root, cfg } = fixture(t);
  upload(cfg, root);
  let account = 'sender-a';
  const service = new StickerService(cfg, { account: () => account, rng: () => 0 });
  const plan = (chatId, chatTitle = '同名') => service.plan({ platform: 'wechat', chatId, chatTitle }, '开心');
  const a = plan('peer-a'), b = plan('peer-b');
  assert.ok(a && b);
  assert.notEqual(a.id, b.id);
  assert.equal(plan('peer-a', '新备注'), null);
  service.claim(b.id);
  service.ack(b.id, 'confirmed');
  assert.equal(service.jobs.get(a.id).status, 'reserved');
  account = 'sender-b';
  assert.notEqual(plan('peer-a').id, a.id);
  assert.throws(() => service.claim(a.id), { statusCode: 409 });
});

test('插件本地和 URL 图按收件人 ID 隔离，改备注后保留在途防重', t => {
  const { root, cfg } = fixture(t);
  const dir = path.join(stickers.stickerDir(cfg, root), '梗Wiki');
  fs.mkdirSync(dir, { recursive: true });
  const file = path.join(dir, 'fixture.gif');
  fs.writeFileSync(file, GIF);
  for (const kind of ['url', 'file']) {
    let account = 'sender-a';
    const service = new StickerService(cfg, { account: () => account });
    service.pluginAllowed = () => true;
    const send = (id, display = '同名', owner = 'demo') => kind === 'url'
      ? service.enqueueImage(file, display, { pluginId: owner }, id)
      : service.enqueueFile(file, id, display, { pluginId: owner });
    const a = send('peer-a'), b = send('peer-b');
    assert.notEqual(a.id, b.id, kind);
    assert.deepEqual([a.chat, a.chatUsername, b.chat, b.chatUsername], ['同名', 'peer-a', '同名', 'peer-b']);
    assert.equal(send('peer-a', '改名').id, a.id);
    assert.notEqual(send('peer-a', '同名', 'other').id, a.id);
    service.claim(b.id);
    service.ack(b.id, 'failed');
    assert.equal(service.jobs.get(a.id).status, 'queued');
    account = 'sender-b';
    assert.deepEqual(service.pending(), []);
    assert.deepEqual(service.gate().jobs, []);
    assert.deepEqual(service.queueStatus().jobs, []);
    assert.equal(service.queueStatus().pending, 0);
    assert.notEqual(send('peer-a').id, a.id);
  }
});

test('HTTP：附件回执保留已核验的失败阶段，旧版回执不能靠错误文案获得凭据', async t => {
  const { root, inst, request, toggle } = await live(t);
  await toggle(true);
  upload(inst.runtime.config, root);
  const service = inst.runtime.stickerService;
  const delivery = {phase:'open',reason:'open_failed',attachmentStarted:false,submitAttempted:false,draftMayRemain:false};
  const logs = [];
  service.logger = {info: line => logs.push(line), warn: line => logs.push(line)};
  for (const report of [delivery, undefined]) {
    const item = service.plan({platform:'wechat',chatId:'peer-test'}, '开心');
    service.claim(item.id);
    const data = {id:item.id,status:'failed',error:'private-exception',delivery:report};
    assert.equal((await request('/api/stickers/ack', data, 'bad-token')).status,403);
    const response = await request('/api/stickers/ack', data, 'sticker-test-token');
    assert.equal(response.status, 200);
    assert.deepEqual(service.jobs.get(item.id).delivery,report);
    const redacted = require('../src/infra/redact').redactSecrets(logs.join(' '));
    assert.ok(redacted.includes('job=' + require('../src/infra/privacy').tagId(item.id)));
    assert.equal((await request('/api/stickers/ack', data, 'sticker-test-token')).status,409);
  }
  assert.match(logs.join(' '), /phase=open.*reason=open_failed/);
  assert.doesNotMatch(logs.join(' '), /private-exception/);
});

test('内核重启后同名失败保留，刷新唯一备注并手动补发只领取一次原图', async t => {
  const account = 'fixture-sender';
  const token = 'sticker-test-token';
  const peer = 'fixture-a';
  const hello = server => server.inst.runtime.gateways.get('wechat')
    .heartbeat({account_wxid:account,account_ok:true});
  const a = await live(t);
  await a.toggle(true);
  hello(a);
  upload(a.inst.runtime.config,a.root,'happy');
  const sync = (server, remark, refreshRequest = 0) =>
    server.request('/api/wechat/contacts/sync', {account,complete:true,source:'database',refreshRequest,
      items:[{wxid:peer,name:'小林',remark}, {wxid:'fixture-b',name:'小林'}]}, token);
  assert.equal((await sync(a,'')).status,200);
  const original = a.inst.runtime.stickerService.plan({platform:'wechat',chatId:peer,chatTitle:'小林'},'开心');
  const id = original.id;
  const claim = await a.request('/api/stickers/claim',{id},token);
  assert.equal(claim.body.item.account,account);
  const delivery = {phase:'resolve',reason:'ambiguous_title',attachmentStarted:false,
    submitAttempted:false,draftMayRemain:false};
  assert.equal((await a.request('/api/stickers/ack',{id,status:'failed',delivery},token)).status,200);
  await a.inst.close();
  const b = await live(t,a.root);
  hello(b);
  const recent = async () => (await b.request('/api/stickers/recent')).body.items[0];
  const pending = async () => (await b.request('/api/stickers/pending',undefined,token)).body.items;
  assert.equal((await recent()).blocked,'refresh_required');
  assert.deepEqual(await pending(),[]);
  const action = await b.request('/api/wechat/contacts/refresh',{});
  assert.equal(action.status,202);
  const marker = action.body.requestedAt;
  assert.equal((await sync(b,'小林（常用）',marker)).status,200);
  const current = (await b.request('/api/wechat/contacts?refreshStatus=1')).body;
  assert.equal(current.refreshCompletedRequest,marker);
  assert.equal((await recent()).label,'小林（常用）');
  assert.equal((await recent()).trace,require('../src/infra/privacy').tagId(id));
  assert.equal((await recent()).canRetry,true);
  assert.deepEqual(await pending(),[]);
  const retry = () => b.request('/api/stickers/retry',{id,attemptId:id});
  const queued = await retry();
  assert.equal(queued.status,202,JSON.stringify(queued.body));
  assert.equal((await retry()).status,409);
  assert.equal((await pending()).length,1);
  const retryId = queued.body.item.id;
  const child = (await b.request('/api/stickers/claim',{id:retryId},token)).body.item;
  assert.equal(child.chatUsername,peer);
  assert.equal(child.chat,'小林（常用）');
  assert.equal(child.contentHash,original.contentHash);
  assert.equal(child.retryOf,id);
  assert.equal((await b.request('/api/stickers/claim',{id:retryId},token)).status,409);
  assert.equal((await b.request('/api/stickers/ack',{id:retryId,status:'confirmed'},token)).status,200);
  assert.equal((await recent()).status,'confirmed');
  assert.equal((await recent()).canRetry,false);
  assert.equal((await retry()).status,409);
  assert.deepEqual(await pending(),[]);
});
