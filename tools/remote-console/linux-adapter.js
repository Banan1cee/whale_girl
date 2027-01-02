'use strict';

const { createConnection } = require('node:net');
const { mkdirSync, readFileSync, renameSync, writeFileSync } = require('node:fs');
const { execFile, spawnSync } = require('node:child_process');
const path = require('node:path');

const cleanText = (value, limit = 128) =>
  typeof value === 'string' ? value.slice(0, limit) : '';
const appRoot = path.resolve(__dirname, '..', '..');

function pluginManagerRequest(request, options = {}) {
  const result = spawnSync(process.execPath, [
    path.join(appRoot, 'linux', 'scripts', 'plugin-manager.js'),
  ], {
    cwd: appRoot,
    env: { ...process.env, ...(options.env || {}) },
    input: JSON.stringify(request),
    encoding: 'utf8',
    timeout: 30000,
    maxBuffer: 32 * 1024 * 1024,
  });
  if (result.error) throw new Error(result.error.message);
  if (result.status !== 0) {
    throw new Error(String(result.stderr || 'Linux plugin manager failed').trim().slice(0, 300));
  }
  let body;
  try {
    body = JSON.parse(String(result.stdout || '').trim().split('\n').pop());
  } catch {
    throw new Error('Linux plugin manager returned invalid JSON.');
  }
  if (body?.ok !== true) {
    throw new Error(body?.error?.message || body?.error?.code || 'Linux plugin manager rejected the request.');
  }
  return body.result;
}

function pluginKind(plugin) {
  const provides = Object.keys(plugin?.provides || {});
  if (provides.some(name => name.startsWith('chat.'))) return 'message';
  if (provides.some(name => name.startsWith('persona.'))) return 'persona';
  return 'tool';
}

function pluginMarket(pluginList) {
  return {
    online: false,
    items: (pluginList.plugins || []).map(plugin => ({
      id: cleanText(plugin.id, 120),
      label: cleanText(plugin.name || plugin.id, 160),
      author: cleanText(plugin.author, 120),
      version: cleanText(plugin.version, 40),
      description: cleanText(plugin.description, 500),
      kind: pluginKind(plugin),
      installed: true,
      enabled: plugin.effectiveEnabled === true,
      fullAccess: plugin.level === 4,
      canInstall: false,
    })),
  };
}

function pluginAction(action, payload = {}, options = {}) {
  const list = () => pluginManagerRequest({ operation: 'list' }, options);
  if (action === 'market-read') return pluginMarket(list());
  if (action === 'market-install') {
    throw new Error('Linux Web market has no online catalog. Install a local ZIP from the launcher or CLI.');
  }
  const id = cleanText(payload.id, 120);
  if (!id) throw new Error('Plugin id is required.');
  if (action === 'market-remove') {
    pluginManagerRequest({ operation: 'uninstall', id }, options);
    return { removed: true, id };
  }
  if (action === 'market-enabled') {
    if (payload.enabled === false) {
      pluginManagerRequest({ operation: 'disable', id }, options);
      return pluginMarket(list());
    }
    const current = (list().plugins || []).find(item => item.id === id);
    if (!current) throw new Error('Plugin is not installed.');
    if (current.level === 4) {
      throw new Error('Full-system-access plugins must be authorized on the local launcher.');
    }
    pluginManagerRequest({
      operation: 'enable',
      id,
      chatAccessApproved: current.level === 3,
    }, options);
    return pluginMarket(list());
  }
  throw new Error('This plugin action is not available.');
}

function runtimePaths(env = process.env) {
  const root = env.XDG_RUNTIME_DIR
    ? path.join(env.XDG_RUNTIME_DIR, 'whale-girl')
    : path.join(env.WHALE_DATA_HOME || path.join(env.HOME || '.', '.local', 'share', 'whale-girl'), 'runtime');
  return {
    socket: env.WHALE_RUNTIME_SOCKET || path.join(root, 'runtime.sock'),
    token: env.WHALE_RUNTIME_TOKEN_FILE || path.join(root, 'runtime.token'),
  };
}

function linuxDataHome(env = process.env) {
  if (env.WHALE_DATA_HOME) return env.WHALE_DATA_HOME;
  if (env.XDG_DATA_HOME) return path.join(env.XDG_DATA_HOME, 'whale-girl');
  return path.join(env.HOME || '.', '.local', 'share', 'whale-girl');
}

function appearanceAction(action, payload = {}, options = {}) {
  const env = options.env || process.env;
  const target = path.join(linuxDataHome(env), 'launcher-ui.json');
  let current = {};
  try {
    current = JSON.parse(readFileSync(target, 'utf8'));
    if (!current || typeof current !== 'object' || Array.isArray(current)) current = {};
  } catch {
    current = {};
  }
  if (action === 'appearance-read') {
    return {
      dark: current.theme !== 'light',
      monet: current.monet !== false,
      halo: current.textHalo !== false,
    };
  }
  const setting = payload.setting;
  if (!['dark', 'monet', 'halo'].includes(setting) || typeof payload.enabled !== 'boolean') {
    throw new Error('Invalid Linux appearance setting.');
  }
  if (setting === 'dark') current.theme = payload.enabled ? 'dark' : 'light';
  if (setting === 'monet') current.monet = payload.enabled;
  if (setting === 'halo') current.textHalo = payload.enabled;
  mkdirSync(path.dirname(target), { recursive: true, mode: 0o700 });
  const temporary = `${target}.${process.pid}.tmp`;
  writeFileSync(temporary, `${JSON.stringify(current, null, 2)}\n`, { mode: 0o600 });
  renameSync(temporary, target);
  return { message: '桌面外观已保存。' };
}

function mapLinuxAction(action, payload = {}) {
  const direct = new Set([
    'start', 'stop', 'restart', 'restart-bridge', 'restart-wechat', 'diagnostics',
    'status', 'logs', 'pairing-create', 'pairing-revoke',
    'restart-runtime',
    'service-enable', 'service-disable',
    'control-status', 'control-claim', 'control-release', 'control-recover',
    'login-status', 'login-qr', 'login-action', 'backup-create', 'backup-inspect', 'backup-restore',
    'migration-preflight',
  ]);
  if (action === 'restart') return { action: 'restart-kernel', payload: {} };
  if (action === 'stop') return { action: 'stop-kernel', payload: {} };
  if (action === 'host-state') return { action: 'status', payload: {} };
  if (action === 'configuration-read' || action === 'configuration-save') {
    if (action === 'configuration-read') {
      return { action: 'config-read', payload: { path: payload.path } };
    }
    return { action: 'config-save', payload: { path: payload.path, body: payload.body } };
  }
  if (action === 'host-config') {
    if (payload.autoStart === true) return { action: 'service-enable', payload: {} };
    if (payload.autoStart === false) return { action: 'service-disable', payload: {} };
    return { error: 'Linux host display policy is unavailable.' };
  }
  if (action === 'host-keep-awake' || action === 'host-wake-display' ||
      action === 'host-display-off' || action === 'host-display-control') {
    return { error: 'Linux power and display operations are not exposed to the Web console.' };
  }
  if (direct.has(action)) return { action, payload };
  return {
    error: 'This action is not available through the Linux runtime control socket.',
  };
}

function requestRuntime(action, payload = {}, options = {}) {
  const paths = runtimePaths(options.env);
  let token;
  try {
    token = readFileSync(paths.token, 'utf8').trim();
  } catch {
    return Promise.reject(new Error('Linux runtime token is unavailable. Start whale-linux first.'));
  }
  if (!/^[a-f0-9]{64}$/i.test(token)) {
    return Promise.reject(new Error('Linux runtime token is invalid.'));
  }
  const body = JSON.stringify({ version: 1, token, action, payload }) + '\n';
  return new Promise((resolve, reject) => {
    const socket = createConnection({ path: paths.socket });
    const chunks = [];
    let size = 0;
    const timeout = setTimeout(() => socket.destroy(new Error('Linux runtime request timed out.')), 40000);
    socket.on('connect', () => socket.write(body));
    socket.on('data', chunk => {
      size += chunk.length;
      if (size > 512 * 1024) socket.destroy(new Error('Linux runtime response is too large.'));
      else chunks.push(chunk);
    });
    socket.on('end', () => {
      clearTimeout(timeout);
      try {
        const response = JSON.parse(Buffer.concat(chunks).toString('utf8').split('\n', 1)[0]);
        if (response?.ok === true) resolve(response.data || {});
        else reject(new Error(response?.error?.message || 'Linux runtime rejected the action.'));
      } catch {
        reject(new Error('Linux runtime returned invalid JSON.'));
      }
    });
    socket.on('error', error => {
      clearTimeout(timeout);
      reject(new Error(error.code === 'ENOENT' || error.code === 'ECONNREFUSED'
        ? 'Linux runtime is not running.' : 'Linux runtime is unreachable.'));
    });
  });
}

function serviceAutoStart(profile, env = process.env, run = execFile) {
  // 容器由 Compose 决定重启策略，缺少 unit 或无权查询时不能误报为关闭。
  if (env.WHALE_PLATFORM === 'docker' || !['desktop', 'server-headless', 'server-browser'].includes(profile)) {
    return Promise.resolve(null);
  }
  const scope = profile === 'desktop' ? '--user' : '--system';
  return new Promise(resolve => {
    run('systemctl', [scope, 'is-enabled', 'whale-girl.service'], { env, timeout: 2000, maxBuffer: 4096 },
      (error, stdout) => {
        const state = stdout.trim();
        if (!error && state === 'enabled') resolve(true);
        else if (error?.code === 1 && state === 'disabled') resolve(false);
        else resolve(null);
      });
  });
}

function hostProjection(status, env = process.env) {
  const components = status.components || {};
  const session = status.session || {};
  return {
    locked: false,
    inputDesktop: session.backend || status.sessionMode || 'linux',
    logonUI: false,
    foreground: session.wechat || 'unknown',
    idleSeconds: 0,
    sessionId: Number.isInteger(status.pid) ? status.pid : null,
    keepAwake: 'off',
    remoteProcessLaunch: true,
    autoStart: typeof status.serviceEnabled === 'boolean' ? status.serviceEnabled : null,
    processLaunchAllowed: true,
    hostname: status.hostname || 'linux',
    uptimeSeconds: Number(status.uptimeSeconds || 0),
    isLaptop: false,
    displayOffBlocked: true,
    displayOffBlockedReason: 'Linux Web control does not change host display or power state.',
    displayControl: false,
    runtime: {
      serviceManager: env.WHALE_PLATFORM === 'docker' ? 'docker' : 'systemd',
      bridgeWaitingLogin: components.bridge?.running === true && components.bridge.state === 'waiting-login',
      overall: status.overall,
      profile: status.profile,
      sessionMode: status.sessionMode,
      wechatMode: status.wechatMode,
      session,
      ports: status.ports || {},
      browserDesktop: status.browserDesktop === true,
      webEnabled: status.webEnabled === true,
      streamPort: Number(status.ports?.stream || 0),
      restartRequired: status.restartRequired === true,
      restartPending: status.restartPending === true,
      restartError: cleanText(status.restartError, 200),
      capabilities: status.capabilities || null,
      uiJobs: status.uiJobs || {},
      fatal: cleanText(status.fatal, 200),
      components,
      control: status.control,
    },
  };
}

function diagnosticLogs(logs) {
  // 远程只展示内核日志器的脱敏行和主管进程写入的启动事件，跳过原始输出和环境信息。
  const { scrubSensitive } = require('../../src/infra/privacy');
  const { redactSecrets } = require('../../src/infra/redact');
  const result = [];
  for (const source of ['kernel', 'bridge']) {
    if (!Array.isArray(logs?.[source])) continue;
    for (const line of logs[source].slice(-60)) {
      if (typeof line !== 'string') continue;
      const match = /^\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)\]\s+(DEBUG|INFO|WARN|ERROR)\s+(.+)$/.exec(line);
      if (source === 'kernel' && match) {
        result.push({ time: match[1], source, level: match[2][0].toLowerCase(),
          text: scrubSensitive(redactSecrets(match[3])).slice(0, 1000) });
      } else if (line.startsWith('{')) {
        let event;
        try { event = JSON.parse(line); } catch { continue; }
        if (event.event !== 'start' || event.component !== source || !Number.isFinite(event.at)) continue;
        const time = new Date(event.at * 1000).toLocaleString('sv-SE', { timeZone: 'Asia/Shanghai' });
        result.push({ time, source, level: 'i', text: '进程启动' });
      }
    }
  }
  return result.sort((a, b) => a.time.localeCompare(b.time));
}

function linuxDiagnostics(runtime, status) {
  const { kernel, bridge } = runtime.components;
  const kernelRunning = kernel?.running === true;
  const kernelReady = kernelRunning && kernel.state === 'running' && status?.ok === true;
  const bridgeRunning = bridge?.running === true;
  const gateway = Array.isArray(status?.gateways) && status.gateways.find(item => item?.platform === 'wechat');
  // 进程允许先于微信登录启动，在线状态还要核对内核当前的网关连接。
  return {
    ok: true, kernelRunning, kernelReady, bridgeRunning,
    bridgeWaitingLogin: bridgeRunning && bridge.state === 'waiting-login',
    bridgeOnline: kernelReady && bridgeRunning && bridge.state === 'running' && gateway?.bridge?.online === true,
    logs: diagnosticLogs(runtime.logs),
  };
}

async function linuxControl(action, payload = {}, options = {}) {
  if (action === 'appearance-read' || action === 'appearance-save') {
    try {
      return { ok: true, ...appearanceAction(action, payload, options) };
    } catch (error) {
      return { ok: false, error: error.message };
    }
  }
  if (['market-read', 'market-install', 'market-enabled', 'market-remove'].includes(action)) {
    try {
      return { ok: true, ...pluginAction(action, payload, options) };
    } catch (error) {
      return { ok: false, error: error.message };
    }
  }
  const mapped = mapLinuxAction(action, payload);
  if (mapped.error) return { ok: false, error: mapped.error };
  try {
    const data = await requestRuntime(mapped.action, mapped.payload, options);
    if (action === 'host-state') {
      data.serviceEnabled = await serviceAutoStart(data.profile, options.env);
      return { ok: true, data: hostProjection(data, options.env) };
    }
    return { ok: true, data };
  } catch (error) {
    return { ok: false, error: error.message };
  }
}

module.exports = {
  hostProjection,
  appearanceAction,
  linuxControl,
  linuxDiagnostics,
  mapLinuxAction,
  pluginAction,
  pluginMarket,
  requestRuntime,
  runtimePaths,
  serviceAutoStart,
};
