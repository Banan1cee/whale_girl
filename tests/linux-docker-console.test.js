'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { consoleListenHost, createConsole } = require('../tools/remote-console/server');
const { hostProjection, mapLinuxAction } = require('../tools/remote-console/linux-adapter');

test('Linux ownership and desktop ports survive the host projection', () => {
  const projection = hostProjection({ wechatMode: 'managed',
    session: { wechatOwner: 'supervisor' }, ports: { stream: 3001 } });
  assert.equal(projection.runtime.wechatMode, 'managed');
  assert.equal(projection.runtime.session.wechatOwner, 'supervisor');
  assert.equal(projection.runtime.ports.stream, 3001);
  assert.equal(mapLinuxAction('login-action', { operation: 'continue' }).action, 'login-action');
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
