'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const { startServer } = require('../server');

const root = path.resolve(__dirname, '..');

/* ---------------- 服务端 + 桥接接线 ---------------- */

async function boot(configPatch = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-care-'));
  const cfg = { server: { port: 0, openBrowser: false }, ...configPatch };
  fs.writeFileSync(path.join(dir, 'config.json'), JSON.stringify(cfg));
  const instance = await startServer({ root: dir, env: {}, port: 0, openBrowser: false });
  return instance;
}

function careHeaders(app, extra = {}) {
  return { 'x-bot-token': app.runtime.gateways.get('wechat').options.inboundToken, 'x-whale-bridge': '1', ...extra };
}

test('care：只读 due 允许本机启动器无 token 读取；生成与回执要求桥接 token', async () => {
  const app = await boot();
  try {
    const headers = careHeaders(app);
    // 启动器状态页以本机会话读取 /api/care/due，不持有桥接 token（status_page.dart:76）。
    assert.equal((await fetch(app.url + '/api/care/due?last=0&sentToday=0')).status, 200, 'due 仅靠全局回环闸，本机读取应放行');
    for (const path of ['/api/care?chat=wxid_test']) {
      assert.equal((await fetch(app.url + path)).status, 403, path + ' 无 token 要拒绝');
      assert.equal((await fetch(app.url + path, { headers: { 'x-bot-token': 'wrong-token' } })).status, 403, path + ' 错 token 要拒绝');
      assert.equal((await fetch(app.url + path, { headers })).status, 200, path + ' 带桥接 token 应放行');
    }
    const receipt = { id: 'care-auth-test', chat: 'wxid_test', text: '认证测试' };
    const post = extra => fetch(app.url + '/api/care/sent', {
      method: 'POST', headers: { 'content-type': 'application/json', ...extra }, body: JSON.stringify(receipt),
    });
    assert.equal((await post({})).status, 403, 'sent 无 token 要拒绝');
    assert.equal((await post({ 'x-bot-token': 'wrong-token' })).status, 403, 'sent 错 token 要拒绝');
    const accepted = await post(headers);
    assert.equal(accepted.status, 200);
    assert.equal((await accepted.json()).ok, true);
  } finally {
    await app.close();
  }
});

test('care：会消耗模型或写入会话的两条路由即使 token 正确也拒绝非回环来源', async () => {
  const { Readable } = require('node:stream');
  const register = require('../src/http/routes/care');
  const handlers = {};
  register({
    get: (route, handler) => { handlers['GET ' + route] = handler; },
    post: (route, handler) => { handlers['POST ' + route] = handler; },
  });
  // 网关故意放行 token：这条用例只证明“回环”是独立于 token 的另一道闸。
  const runtime = { gateways: new Map([['wechat', { verifyToken: () => true }]]) };
  const cases = [
    ['GET', '/api/care', '/api/care?chat=wxid_test'],
    ['POST', '/api/care/sent', '/api/care/sent', { id: 'care-remote', chat: 'wxid_test', text: '远程测试' }],
  ];
  for (const [method, route, url, body] of cases) {
    const req = body === undefined ? {} : Readable.from([Buffer.from(JSON.stringify(body))]);
    Object.assign(req, { method, url, headers: {}, socket: { remoteAddress: '192.0.2.9' } });
    const out = {};
    const res = { writeHead: status => { out.status = status; }, end: data => { out.body = JSON.parse(data); } };
    await handlers[method + ' ' + route](runtime, req, res, { url: new URL(url, 'http://localhost') });
    assert.equal(out.status, 403, route + ' 非回环必须拒绝');
    assert.equal(out.body.error, '桥接 token 不正确');
  }
});
