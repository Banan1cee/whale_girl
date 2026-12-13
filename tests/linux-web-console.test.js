'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { createConsole } = require('../tools/remote-console/server');
const {
  appearanceAction,
  hostProjection,
  mapLinuxAction,
  pluginAction,
  runtimePaths,
} = require('../tools/remote-console/linux-adapter');

test('Linux console maps shared control actions without Windows launcher paths', () => {
  assert.deepEqual(mapLinuxAction('restart'), { action: 'restart-kernel', payload: {} });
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
