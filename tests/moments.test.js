'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { MomentsService } = require('../src/services/moments');
const { Bot } = require('../src/pipeline/bot');
const { Store } = require('../src/memory/store');
const { DEFAULT_CONFIG } = require('../src/infra/config');
const register = require('../src/http/routes/moments');

test('朋友圈：只有主人私聊问到才注入快照上下文', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'moments-chat-'));
  const config = JSON.parse(JSON.stringify(DEFAULT_CONFIG));
  config.persona.master = { names: [], wxids: ['owner'] };
  const store = new Store({ file: path.join(dir, 'store.json'), limits: config.memory });
  const captured = {};
  const llm = {
    isMock: false, model: 'mock', reload() {}, describe() { return {}; },
    async complete({ system, turns }) { captured.system = system; captured.turns = turns; return '好'; },
  };
  const moments = { contextBlock: () => '【朋友圈快照】\n- Peer（2026-11-08 12:00）：春天来了' };
  const bot = new Bot({ config, store, llm, logger: null, mockChunkDelayMs: 0, moments });
  const msg = (extra) => ({ platform: 'web', chatId: 'owner', chatType: 'private',
    senderId: 'owner', senderName: '主人', text: '今天朋友圈有什么', ...extra });
  try {
    const privateReply = await bot.decide(msg({}));
    assert.equal(privateReply.action, 'reply');
    assert.match(privateReply.turns.map((t) => t.content).join('\n'), /【朋友圈快照】/);
    assert.match(privateReply.turns.map((t) => t.content).join('\n'), /春天来了/);

    const groupReply = await bot.decide(msg({ chatId: 'g1', chatType: 'group', atMe: true }));
    assert.ok(groupReply.turns);
    assert.doesNotMatch(groupReply.turns.map((t) => t.content).join('\n'), /【朋友圈快照】/);

    const otherReply = await bot.decide(msg({ chatId: 'other', senderId: 'other', senderName: '别人' }));
    assert.ok(otherReply.turns);
    assert.doesNotMatch(otherReply.turns.map((t) => t.content).join('\n'), /【朋友圈快照】/);
  } finally {
    store.close();
    fs.rmSync(dir, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 });
  }
});

test('朋友圈：结果限量/白名单，路径/定位/评论不传回客户端', () => {
  const s = new MomentsService();
  const j = s.request({ limit: 1 });
  s.claim('test-account');
  const r = s.complete({ id: j.id, account: 'test-account', items: [
    { text: '测试', id: '1', location: 'private', path: 'secret', comments: ['secret'], images: ['secret'] },
    { text: '不返回' },
  ] });
  assert.equal(r.items.length, 1);
  assert.equal(r.items[0].text, '测试');
  assert.ok(!JSON.stringify(r).includes('secret'));
  assert.throws(() => s.complete({ id: j.id, account: 'test-account', items: [] }), { statusCode: 409 });
});

test('朋友圈：账号钉住后其他桥接不能领走任务', () => {
  const s = new MomentsService();
  const j = s.request({ keyword: '春天', account: 'wxid-a' });
  assert.equal(s.claim('wxid-b'), null);
  assert.equal(s.claim('wxid-a').query.keyword, '春天');
  assert.equal(s.result(j.id).status, 'reading');
});

test('朋友圈：超时/过期结果不能污染新任务', () => {
  let now = 1000;
  const s = new MomentsService({ now: () => now });
  const a = s.request(); s.claim('test-account');
  assert.throws(() => s.request(), { statusCode: 409 });
  now += 91000;
  assert.equal(s.result(a.id).status, 'failed');
  const b = s.request();
  assert.throws(() => s.complete({ id: a.id, account: 'test-account', items: [] }), { statusCode: 404 });
  now += 301000;
  assert.throws(() => s.result(b.id), { statusCode: 404 });
  assert.equal(s.job, null);
});

test('朋友圈：限制扫描范围，错误不泄露内部异常', () => {
  const s = new MomentsService();
  for (const limit of [0, -1, 51, 1.5, 'abc']) assert.throws(() => s.request({ limit }), { statusCode: 400 });
  assert.throws(() => s.request(null), { statusCode: 400 });
  const j = s.request(); s.claim('test-account');
  const r = s.complete({ id: j.id, account: 'test-account', error: 'secret path' });
  assert.equal(r.status, 'failed');
  assert.ok(!r.error.includes('secret'));
});

test('朋友圈：所有接口限制本机，桥接写入必须验证 token', async () => {
  const routes = {};
  register({ get: (p, f) => { routes[p] = f; }, post: (p, f) => { routes[p] = f; } });
  const runtime = { moments: new MomentsService(), gateways: new Map([['wechat', { verifyToken: () => false }]]) };
  const remote = { socket: { remoteAddress: '192.0.2.1' } };
  for (const route of Object.values(routes)) {
    await assert.rejects(async () => route(runtime, remote), { statusCode: 403 });
  }
  for (const p of ['/api/moments/claim', '/api/moments/complete', '/api/moments/permission']) {
    await assert.rejects(async () => routes[p](runtime, { socket: { remoteAddress: '127.0.0.1' } }), { statusCode: 403 });
  }
});

test('朋友圈 HTTP 全链路：请求、鉴权领取、回传与读取', async () => {
  const fs = require('node:fs');
  const os = require('node:os');
  const path = require('node:path');
  const { startServer } = require('../server');
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'moments-test-'));
  fs.writeFileSync(path.join(root, 'config.json'), JSON.stringify({
    watchConfig: false, server: { openBrowser: false },
    gateway: { wechat: { enabled: true, inboundToken: 'test-moments-token' } },
  }));
  const app = await startServer({ root, env: { WHALE_LOG_FILE: '' }, port: 0, openBrowser: false });
  const post = (route, body, token = '') => fetch(app.url + route, {
    method: 'POST', headers: { 'Content-Type': 'application/json', 'x-bot-token': token }, body: JSON.stringify(body),
  });
  try {
    const job = await (await post('/api/moments/read', { limit: 2 })).json();
    assert.equal(job.status, 'queued');
    assert.equal((await post('/api/moments/claim', { account: 'test-account' })).status, 403);
    const claimed = await (await post('/api/moments/claim', { account: 'test-account' }, 'test-moments-token')).json();
    assert.equal(claimed.job.id, job.id);
    const permission = await (await post('/api/moments/permission',
      { id: job.id, account: 'test-account' }, 'test-moments-token')).json();
    assert.deepEqual(permission, { ok: true, allowed: true, status: 'reading' });
    const completed = await post('/api/moments/complete', { id: job.id, account: 'test-account', items: [{ text: '测试动态' }] }, 'test-moments-token');
    assert.equal(completed.status, 200);
    const result = await (await fetch(app.url + '/api/moments/result?id=' + job.id)).json();
    assert.equal(result.status, 'done');
    assert.equal(result.items[0].text, '测试动态');

    const settings = await (await fetch(app.url + '/api/moments/settings')).json();
    assert.equal(settings.ok, true);
    assert.equal(settings.autoLike, true);
    const patched = await (await fetch(app.url + '/api/moments/settings', {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ autoLike: false, autoReadEveryHours: 6 }),
    })).json();
    assert.equal(patched.autoLike, false);
    assert.equal(patched.autoReadEveryHours, 6);

    // 启动器按配置路径提交（moments.autoLike），在线路由也要认这种写法。
    const dotted = await (await fetch(app.url + '/api/moments/settings', {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ 'moments.autoLike': true, 'moments.autoReadEveryHours': 4 }),
    })).json();
    assert.equal(dotted.autoLike, true);
    assert.equal(dotted.autoReadEveryHours, 4);

    const auto = await (await fetch(app.url + '/api/moments/settings', {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        'moments.autoComment': true, 'moments.autoCommentMaxPerDay': 2,
        'moments.autoCommentMinGapMinutes': 30, 'moments.autoCommentMaxChars': 24,
        'moments.autoCommentWindow': '08:00-22:00',
        'moments.autoCommentTargets': 'wxid-a wxid-b',
        'moments.autoCommentUseImage': false,
      }),
    })).json();
    assert.equal(auto.ok, true);
    const autoComment = await (await fetch(app.url + '/api/moments/auto-comment')).json();
    assert.equal(autoComment.ok, true);
    assert.equal(autoComment.settings.enabled, true);
    assert.deepEqual(autoComment.settings.targets, ['wxid-a', 'wxid-b']);
    assert.equal(autoComment.settings.maxPerDay, 2);
    assert.equal(autoComment.settings.minGapMinutes, 30);
    assert.equal(autoComment.settings.maxChars, 24);
    assert.equal(autoComment.settings.window, '08:00-22:00');
    assert.equal(autoComment.settings.useImage, false);
    assert.equal(autoComment.status.enabled, true);

    const latest = await (await fetch(app.url + '/api/moments/latest')).json();
    assert.equal(latest.snapshot.items[0].text, '测试动态');

    assert.equal((await fetch(app.url + '/healthz')).status, 200);
  } finally {
    await app.close();
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 8, retryDelay: 80 });
  }
});

test('评论回复执行单独计时，权限复核不续期，超时后拒收迟到结果', () => {
  let now = 1000;
  const service = new MomentsService({ now: () => now });
  const start = (action) => {
    const job = service.start({ action, query: {}, commentAllowed: () => true }, 'a');
    service.claim('a', 'a');
    now += 60000;
    service.begin(job.id, 'a', 'a');
    return { id: job.id, account: 'a', status: 'sent' };
  };
  const reply = start('comments_reply');
  now += 131000;
  assert.equal(service.complete(reply).status, 'done');
  const late = start('comments_reply');
  now += 89000;
  assert.equal(service.begin(late.id, 'a', 'a').allowed, true);
  now += 91001;
  assert.equal(service.result(late.id).status, 'unconfirmed');
  assert.throws(() => service.complete(late), { statusCode: 409 });
  const read = start('comments_read');
  now += 90001;
  assert.equal(service.result(read.id).status, 'failed');
});
