'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const vm = require('node:vm');
const { consoleListenHost, createConsole } = require('../tools/remote-console/server');
test('page commands return QR and backup results without detaching their output', async () => {
  const app = fs.readFileSync(path.join(__dirname, '../tools/remote-console/public/app.js'), 'utf8');
  const command = app.slice(app.indexOf('async function runPageCommand('), app.indexOf('\nfunction featureButton('));
  let refreshes = 0;
  const result = { mime: 'image/png', data: 'fixture', path: '/backup.tar.gz' };
  const context = vm.createContext({
    token: 'fixture', selectedPage: 'account', request: async () => result,
    loadPageSummary: async () => { refreshes += 1; }, notice() {},
  });
  vm.runInContext(command, context);
  assert.equal(await context.runPageCommand('login-qr'), result);
  assert.equal(await context.runPageCommand('backup-create'), result);
  assert.equal(refreshes, 0);
  await context.runPageCommand('voice-save');
  assert.equal(refreshes, 1);
});

test('online Linux setting writes notify the supervisor instead of bypassing it', async t => {
  const token = 'c'.repeat(48);
  const calls = [];
  const server = createConsole({ token, whalePort: 65534, linuxRuntime: true,
    controlLauncher: async (action, payload) => {
      calls.push({ action, payload });
      return { ok: true, data: { ok: true, linuxRestartRequired: true } };
    },
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const response = await fetch(`http://127.0.0.1:${server.address().port}/console/setting`, {
    method: 'POST', headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ key: 'linux.restart.maxAttempts', value: 5 }),
  });
  assert.equal(response.status, 200);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].action, 'configuration-save');
  assert.equal(calls[0].payload.body.patch['linux.restart.maxAttempts'], 5);
});
test('login QR uses a disposable blob allowed by the console CSP', () => {
  const app = fs.readFileSync(path.join(__dirname, '../tools/remote-console/public/app.js'), 'utf8');
  const panel = app.slice(app.indexOf('function loginPanel('), app.indexOf('function loginPanel(') + 3000);
  assert.match(panel, /URL\.createObjectURL\(new Blob/);
  assert.match(panel, /URL\.revokeObjectURL/);
  assert.doesNotMatch(panel, /data:image/);
});
const {
  appearanceAction,
  hostProjection,
  mapLinuxAction,
  pluginAction,
  runtimePaths,
} = require('../tools/remote-console/linux-adapter');

test('Linux console maps shared control actions without Windows launcher paths', () => {
  assert.deepEqual(mapLinuxAction('restart'), { action: 'restart-kernel', payload: {} });
  assert.deepEqual(mapLinuxAction('stop'), { action: 'stop-kernel', payload: {} });
  assert.deepEqual(mapLinuxAction('configuration-read', { path: '/api/config' }), {
    action: 'config-read',
    payload: { path: '/api/config' },
  });
  assert.deepEqual(mapLinuxAction('host-config', { autoStart: true }), {
    action: 'service-enable',
    payload: {},
  });
  assert.match(mapLinuxAction('host-display-off').error, /not exposed/);
});

test('runtime paths use XDG and never LOCALAPPDATA', () => {
  const paths = runtimePaths({
    XDG_RUNTIME_DIR: '/run/user/1000',
    LOCALAPPDATA: 'C:\\ignored',
  });
  assert.equal(paths.socket, path.join('/run/user/1000', 'whale-girl', 'runtime.sock'));
  assert.equal(paths.token, path.join('/run/user/1000', 'whale-girl', 'runtime.token'));
  assert.doesNotMatch(JSON.stringify(paths), /ignored/);
});

test('console only exposes wildcard binding when explicitly requested for containers', () => {
  assert.equal(consoleListenHost(undefined), '127.0.0.1');
  assert.equal(consoleListenHost('0.0.0.0'), '0.0.0.0');
  assert.equal(consoleListenHost('::'), '127.0.0.1');
  assert.equal(consoleListenHost('192.0.2.10'), '127.0.0.1');
});

test('Linux host projection exposes component status and explicit power limitations', () => {
  const projected = hostProjection({
    pid: 123,
    overall: 'running',
    profile: 'server-headless',
    sessionMode: 'xvfb',
    uptimeSeconds: 50,
    session: { backend: 'xvfb', wechat: 'running' },
    components: { kernel: { running: true }, bridge: { running: true } },
  });
  assert.equal(projected.inputDesktop, 'xvfb');
  assert.equal(projected.processLaunchAllowed, true);
  assert.equal(projected.displayControl, false);
  assert.equal(projected.displayOffBlocked, true);
  assert.equal(projected.runtime.components.bridge.running, true);
});

test('Linux Web pages expose login and backup controls through the shared console', async t => {
  const token = 'a'.repeat(48);
  const controlLauncher = async action => {
    if (action === 'login-status') {
      return { ok: true, data: { status: 'logged_in', reason: 'chat_view_ready' } };
    }
    if (action === 'host-state') {
      return {
        ok: true,
        data: {
          autoStart: false,
          runtime: {
            overall: 'running',
            profile: 'server-headless',
            sessionMode: 'xvfb',
            components: { kernel: { running: true }, bridge: { running: true } },
          },
        },
      };
    }
    return { ok: false, error: 'unsupported' };
  };
  const server = createConsole({ token, whalePort: 65534, controlLauncher });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const port = server.address().port;
  const request = body => fetch(`http://127.0.0.1:${port}/console/page`, {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${token}`,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify(body),
  });
  const login = await (await request({ page: 'account' })).json();
  assert.equal(login.login.status, 'logged_in');
  assert.equal(login.login.sessionMode, 'xvfb');
  const system = await (await request({ page: 'system' })).json();
  assert.equal(system.system.profile, 'server-headless');
  assert.equal(system.system.restoreRequiresStoppedRuntime, true);
});

test('expired pairing key is rejected even when the console process stays alive', async t => {
  const token = 'b'.repeat(48);
  const server = createConsole({
    token,
    whalePort: 65534,
    controlLauncher: async () => ({ ok: true, data: {} }),
    pairingExpiresAt: Date.now() - 1000,
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const response = await fetch(`http://127.0.0.1:${server.address().port}/console/status`, {
    headers: { Authorization: `Bearer ${token}` },
  });
  assert.equal(response.status, 401);
  assert.match((await response.json()).error, /过期/);
});

test('Linux plugin market reads installed plugins through the native manager', () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-linux-plugin-market-'));
  const config = path.join(root, 'config');
  const data = path.join(root, 'data');
  fs.mkdirSync(config, { recursive: true });
  fs.mkdirSync(data, { recursive: true });
  fs.writeFileSync(path.join(config, 'config.json'), JSON.stringify({
    features: { plugins: true },
  }));
  const market = pluginAction('market-read', {}, {
    env: {
      WHALE_CONFIG_HOME: config,
      WHALE_DATA_HOME: data,
    },
  });
  assert.equal(market.online, false);
  assert.deepEqual(market.items, []);
});

test('Linux appearance settings write the shared launcher-ui JSON', () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-linux-appearance-'));
  const env = { WHALE_DATA_HOME: root };
  assert.deepEqual(appearanceAction('appearance-read', {}, { env }), {
    dark: true,
    monet: true,
    halo: true,
  });
  appearanceAction('appearance-save', { setting: 'dark', enabled: false }, { env });
  appearanceAction('appearance-save', { setting: 'monet', enabled: false }, { env });
  assert.deepEqual(appearanceAction('appearance-read', {}, { env }), {
    dark: false,
    monet: false,
    halo: true,
  });
  assert.equal(JSON.parse(fs.readFileSync(path.join(root, 'launcher-ui.json'), 'utf8')).theme, 'light');
});
