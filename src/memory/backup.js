'use strict';

/**
 * 记忆备份 / 恢复（只给本机 CLI 和本地文件用，不再有 HTTP 接口、不在 UI 展示正文）。
 *
 * 备份格式 v2：把 data/memory 下的 json/jsonl 原样打包进一个文件；
 * 恢复时先给当前记忆留一份 before-restore 快照，再整体写回。
 */
const fs = require('node:fs');
const path = require('node:path');
const { readJson } = require('../infra/jsonFile');
const { resolveRuntimePaths } = require('../infra/platform');
const { recoverRestore, restoreFiles } = require('./backupRestore');

const object = value => value !== null && typeof value === 'object' && !Array.isArray(value);

const BUNDLE_VERSION = 2;
const KEEP = 20;
const MAX_TOTAL_MB = 300;
const SECRET_SETTING_KEYS = ['apiKey', 'keys', 'visionApiKey', 'voiceApiKey'];

const FILES = [
  { key: 'memory', name: 'memory/' },
  { key: 'personas', name: 'personas/' },
  { key: 'persona', name: 'persona.json' },
  { key: 'settings', name: 'settings.json' },
  { key: 'careState', name: 'care-state.json' },
  { key: 'shareState', name: 'share-state.json' },
];

function stampMs(date = new Date()) {
  return stamp(date) + '-' + String(date.getMilliseconds()).padStart(3, '0');
}

function stamp(date = new Date()) {
  const p = (n) => String(n).padStart(2, '0');
  return `${date.getFullYear()}${p(date.getMonth() + 1)}${p(date.getDate())}-${p(date.getHours())}${p(date.getMinutes())}${p(date.getSeconds())}`;
}

function dataDir(root) {
  // 内核传配置对象，CLI 传已解析的路径，旧调用方仍可传项目根。
  if (typeof root === 'string' && root.trim()) return resolveRuntimePaths(root).dataDir;
  const dir = root?.paths?.dataDir || root?.dataDir;
  if (typeof dir !== 'string' || !dir.trim()) throw new TypeError('未指定记忆数据目录');
  return dir;
}

function backupDir(root) {
  return path.join(dataDir(root), 'backups');
}

function scrubSecrets(settings) {
  if (!settings || typeof settings !== 'object') return settings;
  const copy = JSON.parse(JSON.stringify(settings));
  for (const k of SECRET_SETTING_KEYS) delete copy[k];
  return copy;
}

/** 只打包记忆本体；legacy/archive 是只读备份，不进 bundle（避免越备越大） */
function collectMemoryFiles(memoryDir, strict) {
  const out = {};
  const walk = (dir, rel) => {
    let entries;
    try { entries = fs.readdirSync(dir, { withFileTypes: true }); } catch (err) {
      if (strict && (rel || err.code !== 'ENOENT')) throw err;
      return;
    }
    for (const entry of entries) {
      const r = rel ? `${rel}/${entry.name}` : entry.name;
      if (!rel && (entry.name === 'legacy' || entry.name === 'archive')) continue;
      if (entry.isDirectory()) {
        walk(path.join(dir, entry.name), r);
      } else if (/\.(json|jsonl|txt)$/.test(entry.name)) {
        try { out[r] = fs.readFileSync(path.join(dir, entry.name), 'utf8'); } catch (err) {
          if (strict) throw err;
        }
      }
    }
  };
  walk(memoryDir, '');
  return out;
}

/** 只打包一层用户文件（自建人设预设 / 删除标记），不递归子目录 */
function collectFlatFiles(dir, pattern, strict) {
  const out = {};
  let entries;
  try { entries = fs.readdirSync(dir, { withFileTypes: true }); } catch (err) {
    if (strict && err.code !== 'ENOENT') throw err;
    return out;
  }
  for (const entry of entries) {
    if (!entry.isFile() || !pattern.test(entry.name)) continue;
    try { out[entry.name] = fs.readFileSync(path.join(dir, entry.name), 'utf8'); } catch (err) {
      if (strict) throw err;
    }
  }
  return out;
}

function collect(root, { withSecrets = false, strict = false, legacy = false } = {}) {
  const dir = dataDir(root);
  const bundle = {
    kind: 'whale-girl-memory',
    version: BUNDLE_VERSION,
    createdAt: new Date().toISOString(),
    withSecrets: Boolean(withSecrets),
    files: {},
  };
  if (legacy) {
    // v1 恢复只替换 store.json；把旁边的 v2 目录打包无法撤销这次覆盖。
    const file = path.join(dir, 'store.json');
    if (fs.statSync(file, { throwIfNoEntry: false })) {
      bundle.version = 1;
      bundle.files.store = readJson(file);
      if (!bundle.files.store) throw new Error('旧记忆无法读取，已取消恢复');
    }
  } else {
    const memory = collectMemoryFiles(path.join(dir, 'memory'), strict);
    if (Object.keys(memory).length) bundle.files.memory = memory;
  }
  const personas = collectFlatFiles(path.join(dir, 'personas'), /\.json$/i, strict);
  if (Object.keys(personas).length) bundle.files.personas = personas;
  for (const item of FILES) {
    if (item.key === 'memory' || item.key === 'personas') continue;
    const value = readJson(path.join(dir, item.name));
    if (value === null) continue;
    bundle.files[item.key] = item.key === 'settings' && !withSecrets ? scrubSecrets(value) : value;
  }
  return bundle;
}

function countMessages(raw) {
  if (!raw) return 0;
  let n = 0;
  for (const line of String(raw).split('\n')) if (line.trim()) n += 1;
  return n;
}

function summarize(bundle) {
  const memory = (bundle && bundle.files && bundle.files.memory) || {};
  const chats = new Set();
  let messages = 0;
  let notes = 0;
  for (const [rel, body] of Object.entries(memory)) {
    const m = /^chats\/([0-9a-f]{16})\//.exec(rel);
    if (m) chats.add(m[1]);
    if (/^chats\/[0-9a-f]{16}\/messages\.jsonl$/.test(rel)) messages += countMessages(body);
    // 4.3 起记忆正文在 subjects/ 里（每条 record 一条事实）；people/ 只剩名册
    if (/^subjects\/[0-9a-f]{16}\.json$/.test(rel)) {
      try {
        const file = JSON.parse(body);
        const list = Array.isArray(file) ? file : (file && Array.isArray(file.records) ? file.records : []);
        notes += list.filter((r) => r && r.state === 'active' && (r.kind === 'preference' || r.kind === 'fact')).length;
      } catch { /* 坏文件不影响统计 */ }
    }
  }
  return { sessions: chats.size, messages, notes };
}

// 聊天归档后仍有独立的主体档案；只看消息数或活跃偏好数都会漏备份。
function hasMemory(files) {
  return Boolean(files.store) || Object.keys(files.memory || {}).some((rel) => rel !== 'manifest.json');
}

function writeSnapshot(root, reason = 'manual', { legacy = false } = {}) {
  // 自动/恢复前快照不带 Key：data/backups 经常被用户拷走或上传网盘。
  // 需要显式含 Key 的备份走 exportTo(root, file, { withSecrets: true })。
  const paths = { dataDir: dataDir(root) };
  const bundle = collect(paths, { withSecrets: false, strict: reason === 'before-restore', legacy });
  if (!hasMemory(bundle.files)) return null;
  validateBundle(bundle);

  const dir = backupDir(paths);
  fs.mkdirSync(dir, { recursive: true });
  const stampStr = stampMs();
  let file = path.join(dir, `memory-${stampStr}-${reason}.json`);
  for (let i = 1; fs.existsSync(file); i += 1) {
    file = path.join(dir, `memory-${stampStr}-${reason}-${i}.json`);
  }
  const body = JSON.stringify(bundle);
  if (reason === 'before-restore') {
    const tmp = file + '.' + process.pid + '.tmp';
    try {
      fs.writeFileSync(tmp, body, { flag: 'wx', flush: true });
      if (fs.readFileSync(tmp, 'utf8') !== body) throw new Error('恢复前快照写入校验失败，已取消恢复');
      fs.renameSync(tmp, file);
    } catch (err) {
      if (err.code !== 'EEXIST') {
        try { fs.unlinkSync(tmp); } catch { /* 只移除本次未完成的临时文件 */ }
      }
      throw err;
    }
  } else {
    fs.writeFileSync(file, body, { flag: 'wx' });
  }

  // 时钟回拨或同毫秒写入时，轮转不能误删刚刚生成的回退点。
  const newest = path.basename(file);
  const byTime = (a, b) => a.n === newest ? -1 : b.n === newest ? 1 : b.t - a.t;
  const all = fs.readdirSync(dir)
    .filter((n) => n.startsWith('memory-') && n.endsWith('.json'))
    .map((n) => ({ n, t: fs.statSync(path.join(dir, n)).mtimeMs }))
    .sort(byTime);
  for (const old of all.slice(KEEP)) {
    try { fs.unlinkSync(path.join(dir, old.n)); } catch { /* 删不掉就算了 */ }
  }
  try {
    const files = fs.readdirSync(dir)
      .filter((n) => n.startsWith('memory-') && n.endsWith('.json'))
      .map((n) => ({ n, size: fs.statSync(path.join(dir, n)).size, t: fs.statSync(path.join(dir, n)).mtimeMs }))
      .sort(byTime);
    let total = files.reduce((sum, x) => sum + x.size, 0);
    while (files.length > 3 && total > MAX_TOTAL_MB * 1024 * 1024) {
      const victim = files.pop();
      try {
        fs.unlinkSync(path.join(dir, victim.n));
        total -= victim.size;
      } catch { break; }
    }
  } catch { /* 清理失败不影响备份本身 */ }
  return file;
}

function exportTo(root, destFile, { withSecrets = false } = {}) {
  const bundle = collect(root, { withSecrets });
  if (!hasMemory(bundle.files)) throw new Error('还没有记忆可导出（记忆目录为空）');
  validateBundle(bundle);
  bundle.reason = 'export';
  fs.mkdirSync(path.dirname(path.resolve(destFile)), { recursive: true });
  fs.writeFileSync(destFile, JSON.stringify(bundle), 'utf8');
  return { file: destFile, ...summarize(bundle) };
}

function listBackups(root) {
  const dir = backupDir(root);
  if (!fs.existsSync(dir)) return [];
  return fs.readdirSync(dir)
    .filter((n) => n.startsWith('memory-') && n.endsWith('.json'))
    .map((n) => {
      const full = path.join(dir, n);
      const st = fs.statSync(full);
      return { name: n, file: full, size: st.size, mtime: st.mtime, ...summarize(readJson(full)) };
    })
    .sort((a, b) => b.mtime - a.mtime);
}

function validateBundle(bundle) {
  if (!bundle || bundle.kind !== 'whale-girl-memory') {
    throw new Error('这个文件不是鲸鲸的记忆备份（缺少 kind=whale-girl-memory）');
  }
  const files = bundle.files;
  if (!object(files)) throw new Error('备份里的 files 必须是对象');
  for (const key of ['memory', 'personas', 'store', 'settings', 'persona', 'careState', 'shareState']) {
    if (Object.hasOwn(files, key) && !object(files[key])) throw new Error('备份里的 ' + key + ' 结构不对，已取消恢复');
  }
  // 兼容只有设置和空 memory 标记的旧包，但不能据此清空活跃记忆。
  if (!hasMemory(files) && !(files.memory && FILES.some(({ key }) => key !== 'memory' && files[key]))) {
    throw new Error('备份里没有可恢复的记忆');
  }
  if (files.store && (!object(files.store.sessions) || Object.values(files.store.sessions).some(session => !object(session)))) throw new Error('备份里的 store sessions 结构不对，已取消恢复');
  for (const body of Object.values(files.memory || {})) {
    if (typeof body !== 'string') throw new Error('备份里的记忆文件内容必须是文本，已取消恢复');
  }
  for (const body of Object.values(files.personas || {})) {
    if (typeof body !== 'string') throw new Error('备份里的人设预设内容必须是文本，已取消恢复');
  }
  // 路径穿越防护：记忆包里的 key 只能是相对路径
  for (const rel of Object.keys(files.memory || {})) {
    if (rel.includes('..') || path.isAbsolute(rel) || /^[a-zA-Z]:/.test(rel)) {
      throw new Error('备份里有非法路径，已取消恢复：' + rel);
    }
  }
  for (const rel of Object.keys(files.personas || {})) {
    if (rel.includes('..') || rel.includes('/') || rel.includes('\\') || path.isAbsolute(rel) || /^[a-zA-Z]:/.test(rel)) {
      throw new Error('备份里有非法预设路径，已取消恢复：' + rel);
    }
  }
  return files;
}

/** 从 bundle 恢复；恢复前先另存当前记忆 */
function restoreFrom(root, bundle) {
  const files = validateBundle(bundle);
  const dir = dataDir(root);
  recoverRestore(dir);
  const snapshot = writeSnapshot({ dataDir: dir }, 'before-restore', { legacy: !files.memory && Boolean(files.store) });
  fs.mkdirSync(dir, { recursive: true });
  const restored = [];
  const preparedFiles = {};
  const preparedDirs = {};

  const memory = hasMemory(files) ? files.memory : null;
  if (memory) {
    restored.push('memory/');
  } else if (files.store) {
    // v1 备份：先落回旧文件，下一次启动会走迁移
    preparedFiles['store.json'] = JSON.stringify(files.store);
    restored.push('store.json（旧版，启动后自动迁移）');
  }
  if (files.personas) {
    preparedDirs.personas = files.personas;
    restored.push('personas/');
  }

  for (const item of FILES) {
    if (item.key === 'memory' || item.key === 'personas' || !(item.key in files)) continue;
    let value = files[item.key];
    if (item.key === 'settings') {
      const current = readJson(path.join(dir, item.name)) || {};
      const merged = { ...current, ...value };
      for (const k of SECRET_SETTING_KEYS) {
        if (value[k] === undefined && current[k] !== undefined) merged[k] = current[k];
      }
      if (object(current.keys) || object(value.keys)) merged.keys = { ...(current.keys || {}), ...(value.keys || {}) };
      if (value.provider && value.provider !== current.provider && value.apiKey === undefined) merged.apiKey = (merged.keys || {})[value.provider] || '';
      value = merged;
    }
    preparedFiles[item.name] = JSON.stringify(value, null, 2);
    restored.push(item.name);
  }
  restoreFiles(dir, memory, preparedFiles, preparedDirs);
  return { restored, snapshotCreated: Boolean(snapshot), ...summarize(bundle) };
}

function restoreFromFile(root, file) {
  const bundle = readJson(file);
  if (!bundle) throw new Error('读不了这个文件，或者不是合法 JSON：' + file);
  return restoreFrom(root, bundle);
}

module.exports = {
  BUNDLE_VERSION,
  collect,
  summarize,
  writeSnapshot,
  exportTo,
  listBackups,
  restoreFrom,
  restoreFromFile,
  backupDir,
  FILES,
  KEEP,
};

