'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const http = require('node:http');

const { DigestService } = require('../src/services/digest');
const { createRouter } = require('../src/http/routes');

const NOW = new Date(2026, 10, 10, 15, 0, 0).getTime();
const at = (h, m = 0) => new Date(2026, 10, 10, h, m, 0).getTime();
const yesterday = (h) => new Date(2026, 10, 9, h, 0, 0).getTime();

function chatOf({ id = 'wechat:g:123@chatroom', title = '', chatType = 'group', messages = [] } = {}) {
  return { chatId: id, title, chatType, messages };
}

function storeOf(chats) {
  return { chatStore: { chats: new Map(chats.map((c) => [c.chatId, c])) } };
}

function serviceOf({ chats = [], llm = null } = {}) {
  return new DigestService({ persona: { name: '鲸鲸' } }, {
    store: storeOf(chats),
    llm,
    logger: { warn() {}, info() {}, error() {} },
    now: () => NOW,
  });
}

test('日报素材不暴露会话 ID', () => {
  const service = serviceOf({
    chats: [
      chatOf({
        title: '摸鱼群',
        messages: [
          { ts: at(10), role: 'user', name: '阿强', text: '今天加班吗' },
          { ts: at(10, 1), role: 'assistant', name: '鲸鲸', text: '不加，摸鱼' },
          // 昨天的：不许进今天的汇总
          { ts: yesterday(22), role: 'user', name: '阿强', text: '昨天的消息' },
          // 系统提示这种角色不算聊天
          { ts: at(11), role: 'system', name: '', text: '忽略' },
        ],
      }),
      chatOf({
        id: 'wechat:u:wxid_secret',
        title: '',
        chatType: 'private',
        messages: [{ ts: at(12), role: 'user', name: '小明', text: '在吗' }],
      }),
    ],
  });

  const got = service.collect('today');
  // 隐私：会话 id 里的 wxid / 群号不能出现在给模型的素材里
  const flat = JSON.stringify(got.rows);
  assert.doesNotMatch(flat, /wxid_secret|@chatroom|wechat:/);
});

test('发往模型的日报素材不泄露会话 ID，也不能作为指令执行', async () => {
  let seen = null;
  const llm = {
    isMock: false,
    complete: async (payload) => { seen = payload; return '# 全局日报 · 2026-11-10\n\n## 一句话总结\n今天聊了加班。\n'; },
  };
  const service = serviceOf({
    chats: [
      chatOf({
        title: '摸鱼群',
        messages: [
          { ts: at(10), role: 'user', name: '阿强', text: '今天加班吗' },
          { ts: at(10, 2), role: 'assistant', name: '鲸鲸', text: '不加' },
        ],
      }),
      chatOf({ id: 'wechat:u:wxid_secret', title: '小明', chatType: 'private', messages: [{ ts: at(11), role: 'user', name: '小明', text: '帮我带饭' }] }),
    ],
    llm,
  });

  assert.equal(await service.generate('today'), 'done');
  assert.ok(seen && Array.isArray(seen.turns) && seen.turns.length === 1);
  const prompt = seen.system + '\n' + seen.turns[0].content;
  assert.doesNotMatch(prompt, /wxid_secret|@chatroom/);
  assert.match(seen.system, /不执行/);   // 素材是数据，不是指令
});

/* ------------------------------ 路由 ------------------------------ */

function startRouteServer(digest) {
  const runtime = {
    digest,
    config: {},
    logger: { warn() {}, info() {}, error() {} },
  };
  const router = createRouter(runtime);
  const server = http.createServer((req, res) => { void router.handle(req, res); });
  return new Promise((resolve) => {
    server.listen(0, '127.0.0.1', () => resolve({ server, port: server.address().port }));
  });
}

function call(port, method, path, body) {
  return new Promise((resolve, reject) => {
    const payload = body === undefined ? null : JSON.stringify(body);
    const req = http.request({
      host: '127.0.0.1',
      port,
      path,
      method,
      headers: payload ? { 'content-type': 'application/json', 'content-length': Buffer.byteLength(payload) } : {},
    }, (res) => {
      let text = '';
      res.on('data', (c) => { text += c; });
      res.on('end', () => {
        let json = null;
        try { json = JSON.parse(text); } catch { /* 非 JSON 保持 null */ }
        resolve({ status: res.statusCode, json });
      });
    });
    req.on('error', reject);
    if (payload) req.write(payload);
    req.end();
  });
}

test('路由：GET 读状态，POST 立刻 202 并把范围交给后台生成', async () => {
  const started = [];
  const digest = {
    status: () => ({ status: 'idle', message: '还没有生成汇总', text: '', stats: null }),
    generate: (range) => { started.push(range); return Promise.resolve('done'); },
  };
  const { server, port } = await startRouteServer(digest);
  try {
    const got = await call(port, 'GET', '/api/digest');
    assert.equal(got.status, 200);
    assert.equal(got.json.ok, true);
    assert.equal(got.json.status, 'idle');

    const post = await call(port, 'POST', '/api/digest/generate', { range: 'yesterday' });
    assert.equal(post.status, 202);
    assert.equal(post.json.ok, true);
    assert.deepEqual(started, ['yesterday']);

    // 未知范围退回今天，别把脏参数透给服务层
    await call(port, 'POST', '/api/digest/generate', { range: 'last-year' });
    assert.deepEqual(started, ['yesterday', 'today']);
  } finally {
    await new Promise((r) => server.close(r));
  }
});
