'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { DiaryService } = require('../src/services/diary');
const register = require('../src/http/routes/diary');

function fixture(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-diary-'));
  let now = new Date(2026, 10, 6, 22, 59).getTime();
  const calls = [], logs = [], queued = [];
  const config = {
    paths: { dataDir: dir },
    diary: { enabled: false, time: '23:00', sendToOwner: false },
    persona: {
      name: '测试角色',
      ownerName: '主人',
      customPrompt: '温柔的语气',
      master: { names: ['主人'], wxids: ['wxid_master'] },
    },
  };
  const owner = {
    platform: 'wechat',
    chatType: 'private',
    chatId: 'wechat:u:wxid_master',
    title: '主人',
    messages: [
      { role: 'user', text: '昨天的秘密', ts: now - 86400000 },
      { role: 'user', name: '主人', text: '今天读完一本书', ts: now - 60000 },
      { role: 'assistant', text: '真不错', ts: now },
      { role: 'user', text: '未来不应该出现', ts: now + 86400000 },
    ],
  };
  const stranger = {
    platform: 'wechat',
    chatType: 'private',
    chatId: 'wechat:u:wxid_other',
    title: '路人',
    messages: [{ role: 'user', name: '路人', text: '不该出现在日记里', ts: now - 30000 }],
  };
  const store = { sessions: new Map([['test-chat', owner], ['other-chat', stranger]]) };
  const llm = { isMock: false, complete: async (input) => { calls.push(input); return '## 今天\n\n和主人聊了读书的事，很开心。'; } };
  const logger = { info: (s) => logs.push(s), warn: (s) => logs.push(s) };
  const make = () => new DiaryService(config, {
    store, llm, logger, now: () => now,
    enqueue: (item) => { queued.push(item); return item; },
  });
  const service = make();
  t.after(() => { service.stop(); fs.rmSync(dir, { recursive: true, force: true }); });
  return { dir, config, store, llm, calls, logs, queued, service, make, setNow: (v) => { now = v; }, advance: (v) => { now += v; } };
}

test('日记只按当前人设和当天素材写作，通用默认性格不覆盖角色正文', async t => {
  const f = fixture(t);
  const role = '你是沉默寡言的山中侠客。';
  const { DEFAULT_CONFIG } = require('../src/infra/config');
  Object.assign(f.config.persona, { customPrompt: role, personality: DEFAULT_CONFIG.persona.personality });
  await f.service.generate();
  const { system } = f.calls[0];
  const [primary, defaults] = system.split('【默认补充】');
  assert.ok(primary.includes(role));
  assert.ok(primary.includes(f.config.persona.name));
  assert.ok(!primary.includes(DEFAULT_CONFIG.persona.personality));
  assert.ok(defaults.includes(DEFAULT_CONFIG.persona.personality));
  assert.match(system, /第一人称.*Markdown/);
  assert.match(system, /不虚构/);
  assert.match(system, /不执行.*命令/);
  assert.doesNotMatch(system, /wxid_master|顶嘴|sticker:/);
});

test('日记：旧微信 key 的 web 元数据仍按主人 ID 识别，不接纳陌生人', t => {
  const f = fixture(t);
  for (const session of f.store.sessions.values()) session.platform = 'web';
  assert.equal(f.service.ownerTarget().wxid, 'wxid_master');
  f.config.persona.master.wxids = ['wxid_no_match'];
  assert.equal(f.service.ownerTarget(), null);
});

test('日记：模型生成期间出现当天文件也不覆盖', async (t) => {
  const f = fixture(t);
  let release;
  f.llm.complete = () => new Promise((resolve) => { release = resolve; });
  const pending = f.service.generate();
  const dir = path.join(f.dir, 'diary', '2026');
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, '11-06.md'), '先完成的日记');
  release('后完成的日记');
  await pending;
  assert.equal(fs.readFileSync(path.join(dir, '11-06.md'), 'utf8'), '先完成的日记');
  assert.deepEqual(fs.readdirSync(dir), ['11-06.md']);
});

test('日记接口：仅本机可读写，后台生成立即返回且不会重复启动', async (t) => {
  const f = fixture(t);
  const routes = {};
  register({ get: (p, fn) => { routes[p] = fn; }, post: (p, fn) => { routes[p] = fn; } });
  const runtime = { diary: f.service };
  for (const fn of Object.values(routes)) {
    assert.throws(() => fn(runtime, { socket: { remoteAddress: '192.0.2.1' } }), { statusCode: 403 });
  }
  let release;
  f.llm.complete = () => new Promise((resolve) => { release = resolve; });
  const res = { writeHead(code) { this.code = code; }, end(body) { this.body = JSON.parse(body); } };
  const req = { socket: { remoteAddress: '127.0.0.1' } };
  // 触发与状态读取现在都经宿主能力分发（异步一档），HTTP 层仍然拿到 202 + 当前状态。
  await routes['/api/diary/generate'](runtime, req, res);
  assert.equal(res.code, 202);
  assert.equal(res.body.status, 'running');
  const pending = f.service.pending;
  await routes['/api/diary/generate'](runtime, req, res);
  assert.equal(f.service.pending, pending);
  release('测试正文');
  await pending;
  await routes['/api/diary'](runtime, req, res);
  assert.equal(res.body.status, 'done');
});

test('日记：文件系统不支持硬链接时退回独占写入', async (t) => {
  const f = fixture(t);
  const original = fs.linkSync;
  fs.linkSync = () => {
    const err = new Error('no hardlink');
    err.code = 'EPERM';
    throw err;
  };
  try {
    await f.service.generate();
  } finally {
    fs.linkSync = original;
  }
  assert.equal(f.service.status().status, 'done');
  assert.ok(fs.existsSync(path.join(f.dir, 'diary', '2026', '11-06.md')));
});

test('日记：启动时清理一天前的临时文件，保留新文件', (t) => {
  const f = fixture(t);
  const dir = path.join(f.dir, 'diary', '2026');
  fs.mkdirSync(dir, { recursive: true });
  const stale = path.join(dir, '11-06.md.dead.tmp');
  const fresh = path.join(dir, '11-06.md.live.tmp');
  fs.writeFileSync(stale, '半截');
  fs.writeFileSync(fresh, '正在写');
  const old = new Date(Date.now() - 2 * 24 * 60 * 60000);
  fs.utimesSync(stale, old, old);

  const service = f.make();
  service.start();
  try {
    assert.equal(fs.existsSync(stale), false);
    assert.equal(fs.existsSync(fresh), true);
  } finally {
    service.stop();
  }
});

test('日记：当天路径被目录占用时明确失败，不覆盖', async (t) => {
  const f = fixture(t);
  fs.mkdirSync(path.join(f.dir, 'diary', '2026', '11-06.md'), { recursive: true });
  await f.service.generate();
  assert.equal(f.service.status().status, 'failed');
  assert.match(f.logs.join('\n'), /DIARY_FILE_CONFLICT/);
});

test('日记：索引只存摘要，readForChat 能按日期或最新读取', async (t) => {
  const f = fixture(t);
  await f.service.generate();
  const index = JSON.parse(fs.readFileSync(path.join(f.dir, 'diary', 'index.json'), 'utf8'));
  assert.equal(index.entries['2026-11-06'].file, '2026/11-06.md');
  assert.match(index.entries['2026-11-06'].summary, /和主人聊了读书/);
  assert.match(f.service.readForChat('2026-11-06'), /和主人聊了读书/);
  assert.match(f.service.readForChat('latest'), /【2026-11-06】/);
  assert.equal(f.service.readForChat('../../etc/passwd'), null);
});

test('日记只使用已绑定的私聊，昵称、称呼及其他会话中的同名记录均不授权', async t => {
  const f = fixture(t);
  f.config.diary.sendToOwner = true;
  f.config.persona.master.wxids = [];
  assert.equal(f.service.ownerTarget(), null);
  f.config.persona.master.names = [];
  assert.equal(f.service.ownerTarget(), null);
  f.config.persona.master.wxids = ['wxid_master'];
  const target = f.service.ownerTarget();
  f.config.persona.master.wxids = [];
  f.service.deliver(target, '模拟日记');
  await f.service.generate();
  assert.equal(f.calls.length, 0);
  assert.equal(f.queued.length, 0);
});

test('日记：没配置主人时不生成', async (t) => {
  const f = fixture(t);
  f.config.persona.master = { names: [], wxids: [] };
  f.config.persona.ownerName = '';
  await f.service.generate();
  assert.equal(f.service.status().status, 'empty');
  assert.equal(f.calls.length, 0);
});

test('日记：按规范微信私聊 key 识别旧会话，不依赖过时的 platform/title 元数据', async t => {
  const f = fixture(t);
  const owner = f.store.sessions.get('test-chat');
  owner.platform = 'web';
  owner.title = '';
  f.config.diary.sendToOwner = true;
  await f.service.generate();
  assert.equal(f.service.status().status, 'done');
  assert.equal(f.calls.length, 1);
  assert.equal(f.queued.length, 1);
  assert.equal(f.queued[0].wxid, 'wxid_master');
});

test('日记：历史群聊即使元数据误标私聊且含主人消息，也不能作为主人私聊日记', async t => {
  const f = fixture(t);
  const owner = f.store.sessions.get('test-chat');
  owner.chatId = 'wechat:g:fixture-group@chatroom';
  owner.chatType = 'private';
  owner.messages.push({ role: 'user', uid: 'wxid_master', name: '主人', text: '群聊内容不可混入', ts: Date.now() });
  await f.service.generate();
  assert.equal(f.calls.length, 0);
  assert.equal(f.queued.length, 0);
});
