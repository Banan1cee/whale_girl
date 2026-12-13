'use strict';

const { createConnection } = require('node:net');
const { readFileSync } = require('node:fs');
const path = require('node:path');

const cleanText = (value, limit = 128) =>
  typeof value === 'string' ? value.slice(0, limit) : '';

function runtimePaths(env = process.env) {
  const root = env.XDG_RUNTIME_DIR
    ? path.join(env.XDG_RUNTIME_DIR, 'whale-girl')
    : path.join(env.WHALE_DATA_HOME || path.join(env.HOME || '.', '.local', 'share', 'whale-girl'), 'runtime');
  return {
    socket: env.WHALE_RUNTIME_SOCKET || path.join(root, 'runtime.sock'),
    token: env.WHALE_RUNTIME_TOKEN_FILE || path.join(root, 'runtime.token'),
  };
}

function mapLinuxAction(action, payload = {}) {
  const direct = new Set([
    'start', 'stop', 'restart', 'restart-bridge', 'restart-wechat', 'diagnostics',
    'status', 'logs', 'pairing-create', 'pairing-revoke',
    'restart-runtime',
    'service-enable', 'service-disable',
    'control-status', 'control-claim', 'control-release', 'control-recover',
    'login-status', 'login-qr', 'backup-create', 'backup-inspect', 'backup-restore',
    'migration-preflight',
  ]);
  if (action === 'restart') return { action: 'restart-kernel', payload: {} };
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

function hostProjection(status) {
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
    autoStart: status.serviceEnabled === true,
    processLaunchAllowed: true,
    hostname: status.hostname || 'linux',
    uptimeSeconds: Number(status.uptimeSeconds || 0),
    isLaptop: false,
    displayOffBlocked: true,
    displayOffBlockedReason: 'Linux Web control does not change host display or power state.',
    displayControl: false,
    runtime: {
      overall: status.overall,
      profile: status.profile,
      sessionMode: status.sessionMode,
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

async function linuxControl(action, payload = {}, options = {}) {
  const mapped = mapLinuxAction(action, payload);
  if (mapped.error) return { ok: false, error: mapped.error };
  try {
    const data = await requestRuntime(mapped.action, mapped.payload, options);
    return {
      ok: true,
      data: action === 'host-state' ? hostProjection(data) : data,
    };
  } catch (error) {
    return { ok: false, error: error.message };
  }
}

module.exports = {
  hostProjection,
  linuxControl,
  mapLinuxAction,
  requestRuntime,
  runtimePaths,
};
