'use strict';

const { test } = require('node:test');
const assert = require('node:assert/strict');
const http = require('node:http');
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { isLoopbackRequest } = require('../src/http/security');
const { Gateway } = require('../src/adapters/gateway');

test('无来源地址或自行设置桌面头不构成本机身份', () => {
  const req = { headers: { 'x-whale-desktop-key': 'a'.repeat(64), 'x-bot-token': 'change-me-wechat' }, socket: {} };
  assert.equal(isLoopbackRequest(req), false);
  const gateway = new Gateway({ platform: 'wechat', options: { inboundToken: 'change-me-wechat' } });
  assert.equal(gateway.verifyToken(req, null), false);
  req.socket.remoteAddress = '192.0.2.1';
  assert.equal(isLoopbackRequest(req), false);
  assert.equal(gateway.verifyToken(req, null), false);
});

test('桌面会话校验路径与密钥，消费后不向子进程传递', () => {
  const { takeSession } = require('../src/infra/localIpc');
  const key = crypto.randomBytes(32).toString('hex');
  const name = '\\\\.\\pipe\\whale-' + crypto.randomBytes(16).toString('hex');
  const env = { WHALE_DESKTOP_PIPE: name, WHALE_DESKTOP_KEY: key };
  assert.deepEqual(takeSession(env, 'win32'), { path: name, key });
  assert.deepEqual(env, {});
  for (const invalid of ['localhost', '/tmp/a', name + '/other', name + '\n']) {
    assert.throws(() => takeSession({ WHALE_DESKTOP_PIPE: invalid, WHALE_DESKTOP_KEY: key }, 'win32'));
  }
  assert.throws(() => takeSession({ WHALE_DESKTOP_PIPE: name }, 'win32'));
});

test('Linux/macOS 私有目录内的 Unix socket 独占服务，关闭后清理', {
  skip: process.platform === 'win32',
}, async t => {
  const { startServer } = require('../server');
  const root = fs.mkdtempSync(path.join(fs.realpathSync('/tmp'), 'whale-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const socketPath = path.join(root, 'kernel.sock');
  const key = crypto.randomBytes(32).toString('hex');
  const env = { WHALE_DATA_HOME: root, WHALE_CONFIG_HOME: root,
    WHALE_DESKTOP_PIPE: socketPath, WHALE_DESKTOP_KEY: key };
  fs.chmodSync(root, 0o755);
  const { takeSession } = require('../src/infra/localIpc');
  assert.throws(() => takeSession({ ...env }));
  fs.chmodSync(root, 0o700);
  fs.writeFileSync(socketPath, 'occupied');
  assert.throws(() => takeSession({ ...env }));
  fs.unlinkSync(socketPath);
  const instance = await startServer({ desktopIpc: true, env });
  t.after(() => instance.close());
  assert.equal(instance.server.address(), socketPath);
  assert.equal(instance.port, null);
  assert.equal(fs.statSync(socketPath).mode & 0o777, 0o600);
  const send = secret => new Promise((resolve, reject) => {
    const req = http.request({ socketPath, path: '/api/bridge/heartbeat', method: 'POST',
      headers: { 'x-whale-desktop-key': secret, 'x-bot-token': 'change-me-wechat',
        'content-type': 'application/json' } }, res => { res.resume(); resolve(res.statusCode); });
    req.on('error', reject);
    req.end('{}');
  });
  assert.equal(await send('invalid'), 403);
  assert.equal(await send(key), 200);
  await instance.close();
  assert.equal(fs.existsSync(socketPath), false);
});
