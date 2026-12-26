'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const http = require('node:http');

const { startServer } = require('../server');

test('HTTP：列表 / 取消 / 桥接领取要 token', async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-reminder-http-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 }));
  fs.writeFileSync(path.join(dir, 'config.json'), JSON.stringify({
    server: { port: 0, openBrowser: false },
    gateway: { wechat: { enabled: true, inboundToken: 'change-me-wechat' } },
  }));
  const app = await startServer({ root: dir, env: {}, port: 0, openBrowser: false });
  t.after(() => app.close());

  const get = (p, headers = {}) => new Promise((resolve, reject) => {
    const req = http.request(app.url + p, { headers }, (res) => {
      let body = '';
      res.on('data', (c) => { body += c; });
      res.on('end', () => resolve({ status: res.statusCode, body: body ? JSON.parse(body) : null }));
    });
    req.on('error', reject);
    req.end();
  });
  const post = (p, payload, headers = {}) => new Promise((resolve, reject) => {
    const req = http.request(app.url + p, {
      method: 'POST',
      headers: { 'content-type': 'application/json', ...headers },
    }, (res) => {
      let body = '';
      res.on('data', (c) => { body += c; });
      res.on('end', () => resolve({ status: res.statusCode, body: body ? JSON.parse(body) : null }));
    });
    req.on('error', reject);
    req.write(JSON.stringify(payload || {}));
    req.end();
  });

  const list = await get('/api/reminders');
  assert.equal(list.status, 200);
  assert.deepEqual(list.body.items, []);
  assert.equal(list.body.rules.enabled, true, '列表要带规则，启动器「提醒」页据此回填');
  assert.equal('windows' in list.body.rules, false, '提醒不再有时间段规则');

  const denied = await get('/api/reminders/due');
  assert.equal(denied.status, 403, '没有桥接 token 不许领取');
  const allowed = await get('/api/reminders/due', { 'x-bot-token': 'change-me-wechat', 'x-whale-bridge': '1' });
  assert.equal(allowed.status, 200);
  assert.deepEqual(allowed.body.items, []);
  assert.equal(typeof allowed.body.nextDueAt, 'number');

  const missing = await post('/api/reminders/cancel', { id: 'nope' });
  assert.equal(missing.status, 404);
});
