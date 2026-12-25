'use strict';

// Windows 独立验收入口。只挂真实路由和内存网关，完全不打开用户数据目录。
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const http = require('node:http');
const path = require('node:path');
const fs = require('node:fs');
const { spawn, fork } = require('node:child_process');
const { once } = require('node:events');
const { Router } = require('../../src/http/router');
const { Gateway } = require('../../src/adapters/gateway');
const registerBridge = require('../../src/http/routes/bridge');
const { json } = require('../../src/http/protocol');
const root = path.resolve(__dirname, '../..');

function serve() {
  const token = process.env.WHALE_PROBE_TOKEN;
  const gateway = new Gateway({ platform: 'wechat', options: { inboundToken: token } });
  // 原型没有桌面会话。随机业务令牌按现有远程策略验证，默认令牌仍须被拒绝。
  const runtime = { config: { server: { allowRemote: true }, gateway: { wechat: { inboundToken: token } } }, gateways: new Map([['wechat', gateway]]), logger: console };
  const router = new Router(runtime);
  registerBridge(router);
  const counts = { slow: 0, drops: 0, bytes: 0, echoes: 0, heartbeats: 0 };
  const server = http.createServer((req, res) => {
    res.setHeader('Connection', 'close');
    if (req.url === '/api/bridge/heartbeat' || req.url === '/healthz') {
      if (req.url === '/api/bridge/heartbeat') {
        res.once('finish', () => { if (res.statusCode === 200) counts.heartbeats++; });
      }
      return router.handle(req, res);
    }
    if (req.headers['x-bot-token'] !== token) return json(res, 403, { ok: false });
    const binary = data => {
      res.writeHead(200, { 'content-length': data.length, 'content-type': 'application/octet-stream' });
      res.end(data);
    };
    switch (req.url) {
      case '/probe/bytes':
        counts.bytes++;
        return setTimeout(() => binary(Buffer.alloc(16384, 66)), 20);
      case '/probe/slow':
        counts.slow++;
        return setTimeout(() => json(res, 200, { ok: true }), 800);
      case '/probe/echo': {
        const chunks = [];
        let n = 0;
        req.on('data', part => {
          n += part.length;
          if (n > 2 * 1024 * 1024) req.destroy();
          else chunks.push(part);
        });
        return req.on('end', () => { counts.echoes++; binary(Buffer.concat(chunks)); });
      }
      case '/probe/drop':
        req.resume();
        return req.on('end', () => { counts.drops++; req.socket.destroy(); });
      case '/probe/stats':
        return json(res, 200, { ...counts, online: gateway.status().bridge.online });
      case '/probe/interrupt':
        process.send('pending');
        return;
      default:
        return json(res, 404, { ok: false });
    }
  });
  process.on('disconnect', () => process.exit(0));
  server.listen(process.argv[3], () => process.send('ready'));
}

function request(endpoint, route, method = 'GET') {
  return new Promise((resolve, reject) => {
    const req = http.request({ socketPath: endpoint.pipe, path: route, method, agent: false,
      headers: { 'x-bot-token': endpoint.token, 'content-type': 'application/json' },
      timeout: 4000 }, res => {
      let raw = '';
      res.on('data', part => { raw += part; });
      res.on('end', () => resolve({ status: res.statusCode, body: JSON.parse(raw) }));
    });
    req.on('timeout', () => req.destroy(new Error('request timeout')));
    req.on('error', reject);
    req.end(method === 'POST' ? '{}' : undefined);
  });
}

async function client(exe, args, endpoint) {
  const child = spawn(exe, [...args, endpoint.pipe], {
    cwd: root, windowsHide: true, stdio: ['ignore', 'inherit', 'inherit'],
    env: { ...process.env, WHALE_PROBE_TOKEN: endpoint.token }, timeout: 60000
  });
  const [code, signal] = await once(child, 'exit');
  assert.equal(code, 0, path.basename(exe) + ' client failed ' + (signal || code));
}

async function launch(token) {
  const pipe = '\\\\.\\pipe\\whale-probe-' + crypto.randomBytes(16).toString('hex');
  const child = fork(__filename, ['--server', pipe], { cwd: root, windowsHide: true,
    env: { ...process.env, WHALE_PROBE_TOKEN: token } });
  try {
    const [msg] = await once(child, 'message', { signal: AbortSignal.timeout(10000) });
    assert.equal(msg, 'ready');
    return { child, pipe, token };
  } catch (error) {
    child.kill();
    throw error;
  }
}

async function end(endpoint) {
  if (endpoint.child.exitCode !== null || endpoint.child.signalCode !== null) return;
  const exited = once(endpoint.child, 'exit');
  endpoint.child.kill();
  await exited;
}

async function verifyRestart(python) {
  const original = await launch(crypto.randomBytes(32).toString('hex'));
  let next, child;
  try {
    const pending = once(original.child, 'message', { signal: AbortSignal.timeout(8000) });
    child = spawn(python, ['-B', 'tests/ipc_probe/client.py', original.pipe, '--restart'], {
      cwd: root, windowsHide: true, stdio: ['pipe', 'inherit', 'inherit'], timeout: 20000,
      env: { ...process.env, WHALE_PROBE_TOKEN: original.token },
    });
    const exited = once(child, 'exit');
    const [message] = await Promise.race([pending, exited]);
    assert.equal(message, 'pending');
    await end(original);
    next = await launch(crypto.randomBytes(32).toString('hex'));
    child.stdin.end(JSON.stringify({ pipe: next.pipe, token: next.token }) + '\n');
    assert.equal((await exited)[0], 0);
    assert.equal((await request(next, '/probe/stats')).body.heartbeats, 1);
  } finally {
    if (child && child.exitCode === null) child.kill();
    await end(original);
    if (next) await end(next);
  }
}

function dartExecutable() {
  if (process.env.WHALE_PROBE_DART) return process.env.WHALE_PROBE_DART;
  for (const dir of process.env.PATH.split(path.delimiter)) {
    if (!path.isAbsolute(dir)) continue;
    const sdk = path.join(dir, 'cache/dart-sdk/bin/dart.exe');
    if (fs.existsSync(sdk)) return sdk;
  }
  return 'dart.exe';
}

async function run() {
  assert.equal(process.platform, 'win32', 'Windows only');
  const beat = '/api/bridge/heartbeat';
  const control = await launch('change-me-wechat');
  try {
    assert.equal((await request(control, '/healthz')).status, 200);
    // 对照组复现原始默认令牌不接受无远端 IP 的请求，不更改生产鉴权。
    assert.equal((await request(control, beat, 'POST')).status, 403);
    const pending = once(control.child, 'message', { signal: AbortSignal.timeout(5000) });
    const interrupted = assert.rejects(request(control, '/probe/interrupt'), { code: 'ECONNRESET' });
    await pending;
    await end(control);
    await interrupted;
  } finally { await end(control); }

  const current = await launch(crypto.randomBytes(32).toString('hex'));
  try {
    assert.notEqual(current.pipe, control.pipe);
    await assert.rejects(request(control, '/healthz'));
    assert.equal((await request({ ...current, token: control.token }, beat, 'POST')).status, 403);
    assert.equal((await request(current, beat, 'POST')).status, 200);
    const stats = async () => (await request(current, '/probe/stats')).body;
    const standalone = process.argv.includes('--node-only');
    if (!standalone && !process.argv.includes('--dart-only')) {
      const exe = process.env.WHALE_PROBE_PYTHON || path.join(root, 'runtime/python/python.exe');
      await verifyRestart(exe);
      await client(exe, ['-B', 'tests/ipc_probe/client.py'], current);
      const python = await stats();
      assert.equal(python.bytes, 600);
      assert.equal(python.drops, 1);
      assert.equal(python.echoes, 1);
      assert.ok(python.heartbeats >= 2);
    }
    if (!standalone && !process.argv.includes('--python-only')) {
      const before = await stats();
      await client(dartExecutable(),
        ['launcher_flutter/test/ipc_probe_client.dart'], current);
      const dart = await stats();
      assert.equal(dart.heartbeats, before.heartbeats + 1);
      assert.equal(dart.bytes, before.bytes + 1);
      assert.equal(dart.drops, before.drops + 1);
      assert.equal(dart.slow, before.slow + 1);
    }
    const summary = await stats();
    assert.equal(summary.online, true);
    console.log('IPC probe passed', summary);
  } finally { await end(current); }
}

if (process.argv[2] === '--server') serve();
else run().catch(error => { console.error(error); process.exitCode = 1; });
