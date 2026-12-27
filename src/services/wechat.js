'use strict';

const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const crypto = require('node:crypto');
const { spawn } = require('node:child_process');
const { textMeta } = require('../infra/privacy');

/* ---------------- 微信多账号：给启动器列账号 / 选账号 ---------------- */

/** 某个账号目录里 .db 的最新修改时间（只 stat，不解密，毫秒级） */
function newestDbMtime(storageDir) {
  let newest = 0;
  const stack = [storageDir];
  while (stack.length) {
    const dir = stack.pop();
    let entries = [];
    try {
      entries = fs.readdirSync(dir, { withFileTypes: true });
    } catch {
      continue;
    }
    for (const entry of entries) {
      const full = path.join(dir, entry.name);
      if (entry.isDirectory()) {
        stack.push(full);
        continue;
      }
      if (!entry.name.endsWith('.db') || /-(wal|shm)$/.test(entry.name)) continue;
      try {
        newest = Math.max(newest, fs.statSync(full).mtimeMs);
      } catch {
        /* 读不到就算了 */
      }
    }
  }
  return newest;
}

/** 微信 4.x 数据目录的常见名字（和桥接 bridge/wechat_db.py 的 DB_ROOT_NAMES 保持一致） */
const DB_ROOT_NAMES = ['xwechat_files', 'WeChat Files', 'xwechat_files_data'];
const LINUX_DEFAULT_DB_DIRS = [
  ['文档', 'xwechat_files'],
  ['Documents', 'xwechat_files'],
  ['.local', 'share', 'wechat', 'xwechat_files'],
  ['xwechat_files'],
];

/**
 * 扫 dbDir 下所有账号目录（判定标准：子目录里有 db_storage）。
 *
 * 口径必须和桥接 `looks_like_db_root` / `find_account_dirs` 一致，四种布局都认：
 *   1) <dbDir>/<账号>/db_storage                        标准
 *   2) <dbDir>/xwechat_files/<账号>/db_storage           数据根填高了一层
 *   3) <dbDir>/db_storage                                直填账号目录
 *   4) dbDir 本身就是 …/<账号>/db_storage                 直填 db_storage
 * 以前只数直接子目录，于是用户把 dbDir 填成 `E:\WeChat Files`（真实库在它下面的
 * `xwechat_files` 里）时，启动器列账号 0 个，桥接也报「一个都没有」。
 */
function scanWechatAccounts(dbDir) {
  const out = [];
  if (!dbDir) return out;
  const seen = new Set();
  const push = (account, storage) => {
    if (!account || seen.has(account)) return;
    seen.add(account);
    out.push({
      account,
      // 目录名末尾 4 位是微信加的哈希，去掉就是 wxid（和 wechatauto 的规则一致）
      wxid: account.replace(/_\w{4}$/, ''),
      lastActive: newestDbMtime(storage),
    });
  };
  const bases = [dbDir, ...DB_ROOT_NAMES.map((n) => path.join(dbDir, n))];
  for (const base of bases) {
    let names = [];
    try {
      names = fs.readdirSync(base);
    } catch {
      continue;
    }
    for (const name of names) {
      const dir = path.join(base, name);
      try {
        if (!fs.statSync(dir).isDirectory()) continue;
      } catch {
        continue;
      }
      const storage = path.join(dir, 'db_storage');
      if (fs.existsSync(storage)) push(name, storage);
    }
  }
  const norm = path.normalize(dbDir);
  const direct = path.join(dbDir, 'db_storage');
  if (fs.existsSync(direct)) {
    push(path.basename(norm), direct);
  } else if (path.basename(norm).toLowerCase() === 'db_storage') {
    push(path.basename(path.dirname(norm)), norm);
  }
  out.sort((a, b) => b.lastActive - a.lastActive);
  return out;
}

function readAccountsCache(config) {
  try {
    const raw = JSON.parse(fs.readFileSync(path.join(config.paths.dataDir, 'accounts.json'), 'utf8').replace(/^\uFEFF/, ''));
    if (raw && Array.isArray(raw.accounts)) return raw;
  } catch {
    /* 没有缓存是正常情况（桥接还没跑过 --list-accounts） */
  }
  return null;
}

/** 把配置里写的账号（目录名 / wxid / 昵称）对上实际目录 */
function matchAccountDir(accounts, wanted) {
  const w = String(wanted || '').trim();
  if (!w) return '';
  const exact = accounts.find((a) => a.account === w);
  if (exact) return exact.account;
  const byWxid = accounts.filter((a) => a.wxid === w);
  if (byWxid.length) return byWxid.length === 1 ? byWxid[0].account : '';
  const loose = accounts.filter(
    (a) => a.account.toLowerCase().startsWith(w.toLowerCase()) || (a.nick && a.nick === w)
  );
  return loose.length === 1 ? loose[0].account : '';
}

function autoDiscoveryAllowed(config, options) {
  if (typeof options.allowAutoDiscovery === 'boolean') return options.allowAutoDiscovery;
  if (options.home) return true;
  return true;
}

function resolveWechatDbDir(config, cache, options = {}) {
  const platform = options.platform || process.platform;
  const configured = String((config.wechat && config.wechat.dbDir) || '').trim();
  if (configured) {
    return { dbDir: configured, source: 'config' };
  }
  const cached = String((cache && cache.dbDir) || '').trim();
  if (platform !== 'linux') {
    return { dbDir: cached, source: cached ? 'cache' : '' };
  }
  if (!autoDiscoveryAllowed(config, options)) {
    return { dbDir: cached, source: cached ? 'cache' : '' };
  }
  const home = path.resolve(options.home || os.homedir());
  const candidates = [];
  if (cached) candidates.push(cached);
  for (const parts of LINUX_DEFAULT_DB_DIRS) {
    candidates.push(path.join(home, ...parts));
  }
  for (const candidate of [...new Set(candidates)]) {
    if (scanWechatAccounts(candidate).length) {
      return { dbDir: candidate, source: candidate === cached ? 'cache' : 'auto' };
    }
  }
  const firstExisting = candidates.find((candidate) => {
    try { return fs.statSync(candidate).isDirectory(); } catch { return false; }
  });
  return { dbDir: firstExisting || candidates[0] || '', source: firstExisting ? 'auto' : '' };
}

function writeAccountsCache(config, payload) {
  fs.mkdirSync(config.paths.dataDir, { recursive: true });
  const file = path.join(config.paths.dataDir, 'accounts.json');
  const temporary = `${file}.${crypto.randomUUID()}.tmp`;
  let descriptor;
  let owned = false;
  try {
    descriptor = fs.openSync(temporary, 'wx', 0o600);
    owned = true;
    fs.writeFileSync(descriptor, JSON.stringify(payload, null, 2), 'utf8');
    fs.closeSync(descriptor);
    descriptor = undefined;
    fs.renameSync(temporary, file);
    owned = false;
  } finally {
    if (descriptor !== undefined) {
      try { fs.closeSync(descriptor); } catch { /* 保留原始写入错误 */ }
    }
    if (owned) {
      try { fs.unlinkSync(temporary); } catch { /* 保留原始写入错误 */ }
    }
  }
  return file;
}

function refreshLinuxWechatAccounts(runtime, options = {}) {
  const payload = wechatAccountsPayload(runtime, options);
  if (!payload.dbDir) {
    return {
      ok: false,
      code: 'wechat_db_dir_not_found',
      error: 'wechat_db_dir_not_found：没有找到 Linux 微信数据目录',
    };
  }
  if (!payload.accounts.length) {
    return {
      ok: false,
      code: 'wechat_accounts_not_found',
      error: 'wechat_accounts_not_found：没有扫描到 Linux 微信账号，请确认微信已登录且目录可读',
      dbDir: payload.dbDir,
    };
  }
  const cache = readAccountsCache(runtime.config);
  const nickMap = new Map(((cache && cache.accounts) || []).map((a) => [a.account, a.nick || '']));
  const accounts = payload.accounts.map((account) => ({
    account: account.account,
    wxid: account.wxid,
    lastActive: account.lastActive,
    nick: nickMap.get(account.account) || '',
  }));
  const next = { dbDir: payload.dbDir, generatedAt: Date.now(), accounts };
  try {
    const file = writeAccountsCache(runtime.config, next);
    return { ok: true, cache: next, file, mode: 'linux-readonly' };
  } catch (err) {
    return {
      ok: false,
      code: 'accounts_cache_write_failed',
      error: `accounts_cache_write_failed：${err.code || err.name || 'write_error'}`,
      dbDir: payload.dbDir,
    };
  }
}

function wechatAccountsPayload(runtime, options = {}) {
  const { config, gateways } = runtime;
  const cache = readAccountsCache(config);
  const resolveOptions = { ...options };
  if (resolveOptions.allowAutoDiscovery === undefined) {
    resolveOptions.allowAutoDiscovery = Boolean(
      options.home || (gateways && typeof gateways.get === 'function')
    );
  }
  const resolved = resolveWechatDbDir(config, cache, resolveOptions);
  const dbDir = resolved.dbDir;
  const nickMap = new Map(((cache && cache.accounts) || []).map((a) => [a.account, a.nick || '']));
  const accounts = scanWechatAccounts(dbDir).map((a) => ({
    ...a,
    nick: nickMap.get(a.account) || '',
    active: false,
  }));
  const wanted = String((config.wechat && config.wechat.account) || '').trim();
  const current = matchAccountDir(accounts, wanted) || (wanted ? '' : '');
  for (const a of accounts) a.active = a.account === current;
  const gw = gateways && typeof gateways.get === 'function' ? gateways.get('wechat') : null;
  const bridge = gw ? gw.status().bridge : null;
  return {
    ok: true,
    dbDir,
    dbDirSource: resolved.source,
    wanted,
    current,
    accounts,
    live: bridge
      ? {
        online: bridge.online,
        account: bridge.account,
        nick: bridge.accountNick,
        ok: bridge.accountOk,
        why: bridge.accountWhy,
        guard: bridge.accountGuard,
      }
      : null,
  };
}

/** 让桥接脚本扫一遍账号（会开库读昵称，慢；只在用户点「刷新」时调） */
function refreshWechatAccounts(runtime, timeoutMs = 30000, options = {}) {
  const { config, logger } = runtime;
  const platform = options.platform || process.platform;
  if (platform === 'linux') {
    return Promise.resolve(refreshLinuxWechatAccounts(runtime, { ...options, platform }));
  }
  const bundled = path.join(config.root, 'runtime', 'python', 'python.exe');
  const exe = fs.existsSync(bundled) ? bundled : 'python';
  const portable = platform === 'win32' && exe === bundled;
  const script = path.join(config.root, 'bridge', '__main__.py');
  if (!fs.existsSync(script)) return Promise.resolve({ ok: false, error: '找不到 bridge/__main__.py' });
  return new Promise((resolve) => {
    let settled = false;
    const env = { ...process.env, PYTHONIOENCODING: 'utf-8', PYTHONUTF8: '1' };
    // -I 会忽略 UTF-8 环境设置，非 ASCII 昵称可能让扫描输出失败。
    if (portable) env.PYTHONNOUSERSITE = '1';
    // 和启动脚本一样：清掉残留代理，否则取数据库密钥那一步会连不上（不影响本机读库，但省得踩坑）
    for (const k of ['HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'http_proxy', 'https_proxy', 'all_proxy']) delete env[k];
    let child;
    try {
      const args = ['-u', script, '--list-accounts'];
      if (portable) args.unshift('-s');
      child = spawn(exe, args, { cwd: config.root, windowsHide: true, env });
    } catch (err) {
      return resolve({ ok: false, error: err.message });
    }
    let tail = '';
    const finish = (result) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      // 子进程输出里常有账号目录和昵称，只记长度；详细现场由桥接自己的脱敏日志负责。
      if (tail) logger.debug?.('[accounts] 扫描输出 ' + textMeta(tail));
      resolve(result);
    };
    const timer = setTimeout(() => {
      try {
        child.kill();
      } catch {
        /* ignore */
      }
      finish({ ok: false, error: '扫描账号超时（微信没登录，或读不到数据库密钥）' });
    }, timeoutMs);
    child.stdout.on('data', (d) => { tail = (tail + String(d)).slice(-1200); });
    child.stderr.on('data', (d) => { tail = (tail + String(d)).slice(-1200); });
    child.on('error', (err) => finish({ ok: false, error: err.message }));
    child.on('close', (code) => {
      if (code !== 0) return finish({ ok: false, error: '扫描账号失败，请确认微信已登录并查看诊断日志' });
      const cache = readAccountsCache(config);
      finish(cache ? { ok: true, cache } : { ok: false, error: '扫描没拿到账号（看 data/wechat-bridge-4x.log）' });
    });
  });
}

module.exports = {
  newestDbMtime,
  scanWechatAccounts,
  resolveWechatDbDir,
  readAccountsCache,
  matchAccountDir,
  wechatAccountsPayload,
  refreshWechatAccounts,
};
