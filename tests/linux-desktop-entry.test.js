'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const http = require('node:http');
const net = require('node:net');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { createConsole } = require('../tools/remote-console/server');
const { createDesktopProxy } = require('../tools/remote-console/desktop-proxy');

async function fixture(t, { visual = true, pairingExpiresAt = 0 } = {}) {
  const requests = [];
  const upgrades = [];
  const sockets = new Set();
  const stream = http.createServer((req, res) => {
    requests.push({ url: req.url, headers: req.headers });
    if (req.url === '/api/status') {
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ ok: true, gateways: [] }));
      return;
    }
    res.writeHead(200, { 'Content-Type': 'text/html', 'Content-Security-Policy': "frame-ancestors 'self'", 'Set-Cookie': 'upstream=secret' });
    res.end('<html>wechat fixture</html>');
  });
  stream.on('upgrade', (req, socket) => {
    upgrades.push(req.headers);
    sockets.add(socket);
    socket.on('close', () => sockets.delete(socket));
    socket.on('error', () => {});
    socket.write('HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n');
    socket.on('data', data => socket.write(data));
  });
  await new Promise(resolve => stream.listen(0, '127.0.0.1', resolve));
  let owner = '';
  const calls = [];
  // The host report also reads /api/status. Keep it on the fixture's ephemeral port.
  const server = createConsole({ token: 'a'.repeat(48), linuxRuntime: true, pairingExpiresAt,
    whalePort: stream.address().port,
    desktopPassword: () => 'internal-fixture', controlLauncher: async (action, payload) => {
      calls.push({ action, payload });
      if (action === 'host-state') return { ok: true, data: { runtime: { browserDesktop: visual, ports: { stream: stream.address().port } } } };
      if (action === 'control-claim') {
        if (owner && owner !== payload.owner) return { ok: false, error: 'control busy' };
        owner = payload.owner;
      }
      if (action === 'control-release' && owner === payload.owner) owner = '';
      return { ok: true, data: { owner } };
    } });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const base = `http://127.0.0.1:${server.address().port}`;
  t.after(async () => {
    for (const socket of sockets) socket.destroy();
    server.closeAllConnections();
    stream.closeAllConnections();
    await Promise.all([new Promise(resolve => server.close(resolve)), new Promise(resolve => stream.close(resolve))]);
  });
  async function command(action, cookie, extra = {}) {
    return fetch(base + '/console/desktop/session', { method: 'POST', headers: {
      Authorization: 'Bearer ' + 'a'.repeat(48), 'Content-Type': 'application/json',
      ...(cookie ? { Cookie: cookie } : {}), ...extra,
    }, body: JSON.stringify({ action }) });
  }
  return { base, server, requests, upgrades, calls, command, release: () => { owner = ''; } };
}

function websocket(f, cookie, origin = f.base) {
  return new Promise((resolve, reject) => {
    const socket = net.connect(f.server.address().port, '127.0.0.1');
    const timeout = setTimeout(() => socket.destroy(new Error('websocket timeout')), 3000);
    socket.on('error', reject);
    socket.on('close', () => clearTimeout(timeout));
    socket.once('connect', () => socket.write([
      'GET /console/desktop/ws HTTP/1.1', `Host: 127.0.0.1:${f.server.address().port}`,
      'Connection: Upgrade', 'Upgrade: websocket', 'Sec-WebSocket-Key: fixture',
      'Sec-WebSocket-Version: 13', `Origin: ${origin}`, `Cookie: ${cookie}`, '', '',
    ].join('\r\n')));
    socket.once('data', data => { clearTimeout(timeout); resolve({ socket, data: data.toString() }); });
  });
}

test('visual entry authenticates assets and websocket with one short-lived session', async t => {
  const f = await fixture(t);
  assert.equal((await fetch(f.base + '/console/desktop/')).status, 401);
  assert.equal((await f.command('open', '', { Authorization: '' })).status, 401);
  const opened = await f.command('open');
  assert.equal(opened.status, 200);
  const cookie = opened.headers.get('set-cookie').split(';')[0];
  assert.match(opened.headers.get('set-cookie'), /HttpOnly; SameSite=Strict/);
  assert.equal((await opened.json()).url, '/console/desktop/');
  const page = await fetch(f.base + '/console/desktop/assets/client.js', { headers: { Cookie: cookie } });
  assert.equal(page.status, 200);
  assert.equal(page.headers.get('content-security-policy'), "frame-ancestors 'self'");
  assert.equal(page.headers.get('set-cookie'), null);
  assert.equal(f.requests[0].url, '/console/desktop/assets/client.js');
  assert.equal(f.requests[0].headers.cookie, undefined);
  assert.equal(f.requests[0].headers.authorization, 'Basic ' + Buffer.from('whale:internal-fixture').toString('base64'));
  assert.equal((await f.command('open')).status, 409);
  assert.equal((await f.command('renew', cookie)).status, 200);
  const ws = await websocket(f, cookie);
  assert.match(ws.data, /101 Switching/);
  assert.equal(f.upgrades.length, 1);
  assert.equal(f.upgrades[0].cookie, undefined);
  const disconnected = new Promise(resolve => ws.socket.once('close', resolve));
  assert.equal((await f.command('close', cookie)).status, 200);
  ws.socket.resume();
  await disconnected;
  assert.equal((await fetch(f.base + '/console/desktop/', { headers: { Cookie: cookie } })).status, 401);
  assert.ok(f.calls.some(item => item.action === 'control-release'));
});

test('visual stream rejects foreign origins, same-site sibling origins and unrelated cookies', async t => {
  const f = await fixture(t);
  const opened = await f.command('open');
  const cookie = opened.headers.get('set-cookie').split(';')[0];
  for (const headers of [
    { Origin: 'https://foreign.example' }, { 'Sec-Fetch-Site': 'cross-site' },
    { 'Sec-Fetch-Site': 'same-site' }, { Cookie: 'whaleDesktop=invalid' },
  ]) assert.equal((await fetch(f.base + '/console/desktop/', { headers: { Cookie: cookie, ...headers } })).status, 401);
  assert.equal((await f.command('open', cookie, { Origin: 'https://foreign.example' })).status, 401);
  const ws = await websocket(f, cookie, 'https://foreign.example');
  assert.match(ws.data, /403 Forbidden/);
  ws.socket.destroy();
  assert.equal(f.requests.length, 0);
  assert.equal(f.upgrades.length, 0);
});

test('lease release closes an existing stream and blocks renewal', async t => {
  const f = await fixture(t);
  const opened = await f.command('open');
  const cookie = opened.headers.get('set-cookie').split(';')[0];
  const ws = await websocket(f, cookie);
  const disconnected = new Promise(resolve => ws.socket.once('close', resolve));
  f.release();
  assert.equal((await f.command('renew', cookie)).status, 409);
  ws.socket.resume();
  await disconnected;
});

test('pairing expiry disconnects active streams and invalidates cookies', async t => {
  const f = await fixture(t, { pairingExpiresAt: Date.now() + 2000 });
  const opened = await f.command('open');
  const cookie = opened.headers.get('set-cookie').split(';')[0];
  const ws = await websocket(f, cookie);
  const disconnected = new Promise(resolve => ws.socket.once('close', resolve));
  ws.socket.resume();
  await disconnected;
  assert.equal((await f.command('renew', cookie)).status, 401);
  assert.equal((await fetch(f.base + '/console/desktop/', { headers: { Cookie: cookie } })).status, 401);
});

test('lightweight edition never claims a streaming lease', async t => {
  const f = await fixture(t, { visual: false });
  assert.equal((await f.command('open')).status, 404);
  assert.equal(f.calls.filter(item => item.action === 'control-claim').length, 0);
});

test('host report retains the edition without disclosing internal stream ports', async t => {
  const f = await fixture(t);
  const response = await fetch(f.base + '/console/host', { headers: { Authorization: 'Bearer ' + 'a'.repeat(48) } });
  const result = await response.json();
  assert.deepEqual(f.requests.map(request => request.url), ['/api/status']);
  assert.equal(result.data.kernelReady, true);
  assert.equal(result.data.runtime.browserDesktop, true);
  assert.equal(result.data.runtime.ports, undefined);
});

test('a disconnected browser cannot leave a pending desktop claim behind', async t => {
  const calls = [];
  const req = { headers: {}, socket: {} };
  const res = { destroyed: false, setHeader() {} };
  const proxy = createDesktopProxy({
    enabled: true, password: () => 'internal-fixture',
    control: async (action, payload) => {
      if (action === 'host-state') return { ok: true, data: { runtime: { browserDesktop: true, ports: { stream: 3001 } } } };
      calls.push({ action, owner: payload.owner });
      if (action === 'control-claim' && calls.length === 1) res.destroyed = true;
      return { ok: true, data: {} };
    },
  });
  t.after(() => proxy.dispose());
  await assert.rejects(proxy.command(req, res, 'open'), { status: 409 });
  assert.deepEqual(calls.map(row => row.action), ['control-claim', 'control-release']);
  assert.equal(calls[0].owner, calls[1].owner);
  assert.equal((await proxy.command(req, { setHeader() {} }, 'open')).url, '/console/desktop/');
});

test('the browser waits for desktop lease commands without replaying them', async () => {
  const app = fs.readFileSync(path.join(__dirname, '../tools/remote-console/public/app.js'), 'utf8');
  const command = app.slice(app.indexOf('async function desktopSession('), app.indexOf('async function closeDesktop('));
  const calls = [];
  const context = vm.createContext({
    token: 'fixture', location: { hostname: 'localhost', protocol: 'http:' },
    AbortSignal: { timeout: ms => ms },
    fetch: async (_, options) => {
      calls.push([JSON.parse(options.body).action, options.signal]);
      return { ok: true, json: async () => ({}) };
    },
  });
  vm.runInContext(command, context);
  for (const action of ['open', 'renew', 'close']) await context.desktopSession(action);
  assert.deepEqual(calls, [['open', 44000], ['renew', 44000], ['close', 44000]]);
});

test('visual Docker publishes only the console and UI has an embedded release control', () => {
  const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');
  const compose = read('installer/linux/docker/docker-compose.browser.yml');
  assert.doesNotMatch(compose, /:3001"/);
  const start = read('installer/linux/selkies/start.sh');
  assert.match(start, /--addr=127\.0\.0\.1 --subfolder=console\/desktop/);
  assert.match(start, /--enable-basic-auth=true/);
  const app = read('tools/remote-console/public/app.js');
  assert.doesNotMatch(app, /window\.open\(/);
  assert.match(app, /frame\.src = result\.url/);
  assert.match(app, /desktopSession\('renew'\)/);
  assert.match(app, /desktopSession\('close'\)/);
});
