'use strict';

const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

function expandPath(value) {
  const text = String(value || '').trim();
  if (!text) return '';
  if (text === '~') return os.homedir();
  if (text.startsWith('~/')) return path.join(os.homedir(), text.slice(2));
  return path.resolve(text);
}

function writable(dir) {
  try {
    fs.accessSync(dir, fs.constants.W_OK);
    return true;
  } catch {
    return false;
  }
}

function xdgHome(env, key, fallback) {
  const configured = expandPath(env && env[key]);
  if (configured) return configured;
  return path.join(os.homedir(), fallback);
}

/**
 * Windows and source checkouts keep their historical root/data layout.
 * Installed Linux packages run from a read-only /opt or AppImage mount, so
 * those automatically use XDG directories unless the installer overrides them.
 */
function resolveRuntimePaths(root, env = process.env) {
  const dataOverride = expandPath(env && env.WHALE_DATA_HOME);
  const configOverride = expandPath(env && env.WHALE_CONFIG_HOME);
  const linux = process.platform === 'linux';
  const useXdg = Boolean(dataOverride || configOverride || (linux && !writable(root)));
  const dataDir = dataOverride || (useXdg
    ? path.join(xdgHome(env, 'XDG_DATA_HOME', path.join('.local', 'share')), 'whale-girl')
    : path.join(root, 'data'));
  const configDir = configOverride || (useXdg
    ? path.join(xdgHome(env, 'XDG_CONFIG_HOME', '.config'), 'whale-girl')
    : dataDir);

  return {
    root,
    dataDir,
    configDir,
    configFile: path.join(configDir, 'config.json'),
    settingsFile: path.join(dataDir, 'settings.json'),
    storeFile: path.join(dataDir, 'store.json'),
    logFile: path.join(dataDir, 'whale.log'),
  };
}

module.exports = { expandPath, resolveRuntimePaths };
