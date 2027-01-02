'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { consoleListenHost, createConsole } = require('../tools/remote-console/server');
const { hostProjection, mapLinuxAction, serviceAutoStart } = require('../tools/remote-console/linux-adapter');

test('Linux settings show effective deployment overrides and reject ineffective writes', async t => {
  const token = 'c'.repeat(48);
  const stored = { profile: 'server-headless', browserDesktop: false, ports: { stream: 3001 }, restart: { maxAttempts: 3 } };
  const writes = [];
  const server = createConsole({
    token, linuxRuntime: true, kernelViaLauncher: true,
    linuxManagedSettings: JSON.stringify({
      'linux.profile': 'server-browser', 'linux.browserDesktop': true, 'linux.ports.stream': 3111,
      'group.cooldownSec': 123,
    }),
    controlLauncher: async (action, payload) => {
      if (action === 'configuration-save') writes.push(payload);
      else assert.deepEqual(payload, { method: 'GET', path: '/api/config' });
      return { ok: true, data: { ok: true, config: { linux: stored, group: { cooldownSec: 0 } } } };
    },
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const base = 'http://127.0.0.1:' + server.address().port;
  const headers = { Authorization: 'Bearer ' + token, 'Content-Type': 'application/json' };
  const response = await fetch(base + '/console/settings', { headers });
  assert.equal(response.status, 200);
  const fields = (await response.json()).groups.flatMap(group => group.fields);
  assert.deepEqual(Object.fromEntries(fields.filter(f => f.managed).map(f => [f.key, f.value])), {
    'linux.profile': 'server-browser', 'linux.browserDesktop': true, 'linux.ports.stream': 3111,
  });
  assert.equal(fields.find(f => f.key === 'group.cooldownSec').value, 0);
  assert.equal(stored.profile, 'server-headless');
  for (const [key, value] of [['linux.profile', 'desktop'], ['linux.browserDesktop', false], ['linux.ports.stream', 3211]]) {
    const saved = await fetch(base + '/console/setting', { method: 'POST', headers, body: JSON.stringify({ key, value }) });
    assert.equal(saved.status, 409);
  }
  assert.deepEqual(writes, []);
});

test('Linux ownership and desktop ports survive the host projection', () => {
  const projection = hostProjection({ wechatMode: 'managed',
    session: { wechatOwner: 'supervisor' }, ports: { stream: 3001 } });
  assert.equal(projection.runtime.wechatMode, 'managed');
  assert.equal(projection.runtime.session.wechatOwner, 'supervisor');
  assert.equal(projection.runtime.ports.stream, 3001);
  assert.equal(mapLinuxAction('login-action', { operation: 'continue' }).action, 'login-action');
});

test('Linux auto-start reads systemd policy and leaves Docker and unavailable units unknown', async () => {
  const calls = [];
  const answer = (state, code) => (file, args, options, done) => {
    calls.push([file, ...args]);
    done(code ? { code } : null, state + '\n');
  };
  assert.equal(await serviceAutoStart('server-headless', {}, answer('enabled')), true);
  assert.equal(await serviceAutoStart('desktop', {}, answer('disabled', 1)), false);
  assert.equal(await serviceAutoStart('server-browser', {}, answer('not-found', 4)), null);
  assert.equal(await serviceAutoStart('server-browser', { WHALE_PLATFORM: 'docker' }, answer('enabled')), null);
  assert.equal(calls.length, 3);
  assert.deepEqual(calls[0], ['systemctl', '--system', 'is-enabled', 'whale-girl.service']);
  assert.deepEqual(calls[1], ['systemctl', '--user', 'is-enabled', 'whale-girl.service']);
  assert.equal(hostProjection({}).autoStart, null);
  assert.equal(hostProjection({ serviceEnabled: true }).autoStart, true);
});

test('Linux host card shows the login wait and leaves power policy to the host', () => {
  const app = fs.readFileSync(path.join(__dirname, '../tools/remote-console/public/app.js'), 'utf8');
  const view = app.slice(app.indexOf('function bridgeStatus('), app.indexOf('async function loadHost('));
  const fields = {};
  const host = { runtime: { overall: 'running', bridgeWaitingLogin: true, serviceManager: 'docker' },
    kernelRunning: true, autoStart: null };
  const context = vm.createContext({ host, hostError: '', byId: id => fields[id] ||= { parentElement: {} } });
  vm.runInContext(view, context);
  context.renderHost();
  assert.match(fields['host-kernel'].textContent, /等待微信登录/);
  assert.match(fields['host-auto-start-state'].textContent, /Docker/);
  assert.equal(fields['host-display-control-label'].hidden, true);
  assert.equal(fields['host-keep-awake'].parentElement.hidden, true);
  assert.equal(fields['host-auto-start'].parentElement.hidden, true);
  assert.equal(context.bridgeStatus({ online: false }, true)[0], '等待微信登录');
  host.runtime = undefined;
  host.autoStart = true;
  context.renderHost();
  assert.equal(fields['host-auto-start-state'].textContent, '开');
  assert.equal(fields['host-display-control-label'].hidden, false);
  assert.equal(fields['host-keep-awake'].parentElement.hidden, false);
  assert.equal(fields['host-auto-start'].parentElement.hidden, false);
});

test('Linux diagnostics distinguish a waiting bridge from a stopped or online bridge', async t => {
  const token = 'a'.repeat(48);
  const kernel = { running: true, state: 'running' };
  const bridge = { running: true, state: 'waiting-login' };
  const runtime = {
    components: { kernel, bridge }, environment: { home: 'private-test-directory' },
    logs: {
      kernel: ['[2026-10-17 12:34:56] WARN  retry Bearer private-test-value', 'unstructured-private'],
      bridge: ['{"event":"start","component":"bridge","at":1800000000,"detail":"private-test-detail"}'],
      web: ['private-test-web'],
    },
  };
  let online = true;
  let kernelAvailable = true;
  let requests = 0;
  const server = createConsole({ token, linuxRuntime: true, kernelViaLauncher: true,
    controlLauncher: async (action, payload) => {
      if (action === 'diagnostics') return { ok: true, data: runtime };
      assert.equal(action, 'kernel-request');
      assert.deepEqual(payload, { method: 'GET', path: '/api/status' });
      requests++;
      if (!kernelAvailable) throw new Error('unavailable');
      return { ok: true, data: { ok: true, gateways: [{ platform: 'wechat', bridge: { online } }] } };
    } });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  async function read() {
    const response = await fetch(`http://127.0.0.1:${server.address().port}/console/diagnostics`,
      { headers: { Authorization: `Bearer ${token}` } });
    assert.equal(response.status, 200);
    return response.json();
  }
  const waiting = await read();
  assert.equal(waiting.kernelRunning, true);
  assert.equal(waiting.kernelReady, true);
  assert.equal(waiting.bridgeRunning, true);
  assert.equal(waiting.bridgeWaitingLogin, true);
  assert.equal(waiting.bridgeOnline, false);
  assert.equal(waiting.logs.length, 2);
  assert.equal(waiting.logs[0].level, 'w');
  assert.match(waiting.logs[0].text, /retry/);
  assert.equal(waiting.logs[1].text, '进程启动');
  assert.doesNotMatch(JSON.stringify(waiting), /private|environment/);
  bridge.state = 'running';
  assert.equal((await read()).bridgeOnline, true);
  online = false;
  assert.equal((await read()).bridgeOnline, false);
  kernelAvailable = false;
  const unreachable = await read();
  assert.equal(unreachable.kernelRunning, true);
  assert.equal(unreachable.kernelReady, false);
  kernel.running = bridge.running = false;
  const stopped = await read();
  assert.equal(stopped.kernelRunning, false);
  assert.equal(stopped.bridgeRunning, false);
  assert.equal(stopped.bridgeWaitingLogin, false);
  assert.equal(requests, 4);
});

test('Web diagnostics and login checks allow the Linux control timeout without slowing ordinary reads', async () => {
  const app = fs.readFileSync(path.join(__dirname, '../tools/remote-console/public/app.js'), 'utf8');
  const source = app.slice(app.indexOf('async function request('), app.indexOf('async function run('));
  const delays = [];
  const cleared = [];
  const context = vm.createContext({
    location: { hostname: '127.0.0.1', protocol: 'http:' },
    AbortController,
    setTimeout(_callback, ms) { return delays.push(ms); },
    clearTimeout(id) { cleared.push(id); },
    fetch: async () => ({ ok: true, json: async () => ({}) }),
  });
  vm.runInContext(source, context);
  await context.request('', '/console/diagnostics');
  await context.request('', '/console/page', { page: 'account' });
  for (const action of ['login-refresh', 'login-qr', 'login-action', 'control-claim', 'control-release', 'control-recover']) {
    await context.request('', '/console/page-command', { action });
  }
  await context.request('', '/console/control', { action: 'restart' });
  await context.request('', '/console/status');
  await context.request('', '/console/page', { page: 'system' });
  assert.deepEqual(delays, [...Array(9).fill(44000), 10000, 36000]);
  assert.deepEqual(cleared, delays.map((_, i) => i + 1));
});

test('Web diagnosis shows the login wait and keeps the warning filter functional', async () => {
  const app = fs.readFileSync(path.join(__dirname, '../tools/remote-console/public/app.js'), 'utf8');
  const view = app.slice(app.indexOf('function renderDiagnosticLog('), app.indexOf('async function loadIdentity('));
  const fields = {};
  const context = vm.createContext({ token: '', diagnosticLines: [], byId: id => fields[id] ||= {},
    request: async () => ({ kernelReady: true, bridgeRunning: true, bridgeWaitingLogin: true,
      logs: [{ time: '01:02:03', source: 'kernel', level: 'i', text: 'ready' },
        { time: '01:02:04', source: 'bridge', level: 'w', text: 'waiting' }] }) });
  vm.runInContext(view, context);
  await context.loadDiagnostics();
  assert.equal(fields['diagnostic-status'].textContent, '内核已就绪 · 等待微信登录');
  assert.match(fields['diagnostic-log'].textContent, /ready/);
  fields['diagnostic-errors'].checked = true;
  context.renderDiagnosticLog();
  assert.match(fields['diagnostic-log'].textContent, /waiting/);
  assert.doesNotMatch(fields['diagnostic-log'].textContent, /ready/);
});

test('Web login controls only forward confirmed allowlisted operations', async t => {
  const token = 'e'.repeat(48);
  const calls = [];
  const server = createConsole({ token, whalePort: 65534, linuxRuntime: true,
    controlLauncher: async (action, payload) => {
      calls.push({ action, payload });
      return { ok: true, data: { clicked: true } };
    },
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const command = body => fetch(`http://127.0.0.1:${server.address().port}/console/page-command`, {
    method: 'POST', headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ action: 'login-action', body }),
  });
  assert.equal((await command({ operation: 'continue' })).status, 400);
  assert.equal((await command({ operation: 'send', confirm: true })).status, 400);
  assert.equal(calls.length, 0);
  const response = await command({ operation: 'continue', confirm: true });
  assert.equal(response.status, 200);
  assert.equal(calls[0].action, 'login-action');
  assert.deepEqual(calls[0].payload, { operation: 'continue', confirm: true, owner: 'web' });
});

test('Docker listener requires explicit wildcard binding', () => {
  assert.equal(consoleListenHost(''), '127.0.0.1');
  assert.equal(consoleListenHost('0.0.0.0'), '0.0.0.0');
  assert.equal(consoleListenHost('::'), '127.0.0.1');
});

test('Linux runtime health is not presented as WeChat login', () => {
  const app = fs.readFileSync(path.join(__dirname, '../tools/remote-console/public/app.js'), 'utf8');
  const body = app.slice(app.indexOf('function hostStateLabel('), app.indexOf('\nfunction renderHost('));
  const context = vm.createContext({});
  vm.runInContext(body, context);
  assert.equal(context.hostStateLabel({ runtime: { overall: 'running' } }), 'Linux 会话运行中');
  assert.equal(context.hostStateLabel({ locked: false }), '已登录');
});

test('login refresh replaces the status and available buttons together', async () => {
  const app = fs.readFileSync(path.join(__dirname, '../tools/remote-console/public/app.js'), 'utf8');
  const source = app.slice(app.indexOf('function loginPanel('), app.indexOf('\nfunction systemPanel('));
  class Element {
    constructor() { this.children = []; this.dataset = {}; this.isConnected = true; }
    append(...children) { this.children.push(...children); }
    replaceWith(value) { this.replacement = value; }
  }
  const context = vm.createContext({ document: { createElement: () => new Element() },
    featureButton: (label, action) => Object.assign(new Element(), { label, action }),
    run: action => action(), notice() {},
    runPageCommand: async () => ({ status: 'awaiting_phone', availableActions: [] }),
  });
  vm.runInContext(source, context);
  const panel = context.loginPanel({ status: 'awaiting_login', wechatOwner: 'supervisor', availableActions: ['continue'] });
  const buttons = panel.children.at(-1).children;
  assert.ok(buttons.some(button => button.label === '登录当前账号'));
  assert.equal(buttons.find(button => button.label === '显示登录二维码').dataset.unavailable, 'true');
  await buttons.find(button => button.label === '刷新登录状态').action();
  assert.equal(panel.replacement.children[1].textContent, '等待手机确认');
  assert.ok(!panel.replacement.children.at(-1).children.some(button => button.label === '登录当前账号'));
});

test('QR results stay attached and use a disposable CSP-compatible image', async () => {
  const app = fs.readFileSync(path.join(__dirname, '../tools/remote-console/public/app.js'), 'utf8');
  const command = app.slice(app.indexOf('async function runPageCommand('), app.indexOf('\nfunction featureButton('));
  let refreshes = 0;
  const result = { mime: 'image/png', data: 'fixture' };
  const context = vm.createContext({
    token: 'fixture', selectedPage: 'account', request: async () => result,
    loadPageSummary: async () => { refreshes += 1; }, notice() {},
  });
  vm.runInContext(command, context);
  assert.equal(await context.runPageCommand('login-qr'), result);
  assert.equal(refreshes, 0);
  const panel = app.slice(app.indexOf('function loginPanel('), app.indexOf('function loginPanel(') + 3000);
  assert.match(panel, /URL\.createObjectURL\(new Blob/);
  assert.match(panel, /URL\.revokeObjectURL/);
  assert.doesNotMatch(panel, /data:image/);
});
