'use strict';

const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { acquire } = require('../../src/memory/dataLock');
const { supported } = require('../../src/infra/nodeRuntime');

// 自定义 XDG 目录可能混有用户自己的文件。只移走鲸鲸管理的条目，不递归删除目录。
const dataNames = [
  'memory', 'store.json', 'settings.json', 'knowledge', 'diary', 'reminders.json', 'PAUSED',
  'persona.json', 'personas', 'persona-presets', 'moments', 'media-cache', 'host-tasks.jsonl',
  'care-state.json', 'share-state.json', 'group-idle-state.json', 'search-quota.json', 'startup-page.json',
  'accounts.json', 'calibration.json', 'contacts.json', 'contacts-cache.json', 'bridge-deliveries.json',
  'plugins', 'plugin-data', 'plugin-market', 'announcements.json', 'announcements-cache.json',
  'theme-storage', 'launcher-theme.json', 'launcher-ui.json', 'theme-startup.json', 'theme-startup.json.tmp',
  'launcher.log', 'whale.log', 'whale.log.1', 'logs', 'trace', 'server-port.txt',
  'stickers', 'sticker-categories.json', 'sticker-categories.ignore.json', 'sticker-semantics',
  'sticker-deliveries', 'sticker-packs', 'sticker-presets-state.json',
  'voice-send.json', 'voice-send-jobs', 'voice-send-tests', 'voice',
  'wechat-linux-bridge-state.json', 'wechat-linux-bridge-outbox.json', 'wechat-linux-ui-jobs.json',
];

function checkedHome(value) {
  if (!value || !path.isAbsolute(value)) throw new Error('invalid_path');
  const dir = path.resolve(value);
  if (['/', os.homedir(), os.tmpdir(), process.cwd(), path.dirname(os.homedir()),
    path.join(os.homedir(), '.config'), path.join(os.homedir(), '.local', 'share')].includes(dir)) {
    throw new Error('unsafe_path');
  }
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  const stat = fs.lstatSync(dir);
  if (!stat.isDirectory() || fs.realpathSync(dir) !== dir || stat.uid !== process.getuid()) {
    throw new Error('untrusted_directory');
  }
  return dir;
}

function resetDesktop(env) {
  if (process.platform !== 'linux' || !supported()) throw new Error('unsupported_runtime');
  const data = checkedHome(env.WHALE_DATA_HOME);
  const config = checkedHome(env.WHALE_CONFIG_HOME);
  if (data !== config && (data.startsWith(config + '/') || config.startsWith(data + '/'))) {
    throw new Error('overlap');
  }
  const lock = acquire({ dataDir: data, purpose: 'launcher-reset' });
  const moved = [];
  try {
    const files = [...dataNames.map(name => [data, name]), [config, 'config.json'], [config, 'voice-secret.key']];
    const pending = files.filter(([dir, name]) => {
      const entry = fs.lstatSync(path.join(dir, name), { throwIfNoEntry: false });
      if (!entry) return false;
      if (!(entry.isDirectory() || entry.isFile()) || entry.uid !== process.getuid()) {
        throw new Error('untrusted_entry');
      }
      return true;
    });
    // 跨分区也只在原目录内重命名。配置最后切换，发生异常按相反顺序回滚。
    const backups = new Map();
    const initial = fs.readFileSync(path.join(__dirname, '../../config/config.example.json'), 'utf8');
    JSON.parse(initial);
    for (const [dir, name] of pending) {
      if (!backups.has(dir)) backups.set(dir, fs.mkdtempSync(path.join(dir, '.whale-reset-')));
      const from = path.join(dir, name), to = path.join(backups.get(dir), name);
      fs.renameSync(from, to);
      moved.push([from, to]);
    }
    const temp = path.join(config, '.whale-default-' + process.pid);
    fs.writeFileSync(temp, initial, { mode: 0o600, flag: 'wx' });
    try { fs.linkSync(temp, path.join(config, 'config.json')); }
    finally { try { fs.unlinkSync(temp); } catch { /* 只含默认配置 */ } }
    return { ok: true, backups: [...backups.values()] };
  } catch (error) {
    let incomplete = false;
    for (const [from, to] of moved.reverse()) {
      try {
        if (fs.lstatSync(from, { throwIfNoEntry: false })) incomplete = true;
        else fs.renameSync(to, from);
      } catch { incomplete = true; }
    }
    if (incomplete) throw new Error('rollback_incomplete');
    throw error;
  } finally {
    lock.releaseSync();
  }
}

module.exports = { resetDesktop };
if (require.main === module) {
  try {
    if (process.argv[2] !== '--confirm') throw new Error('confirmation_required');
    console.log(JSON.stringify(resetDesktop(process.env)));
  } catch (error) {
    console.log(JSON.stringify({ ok: false, partial: error.message === 'rollback_incomplete' }));
    process.exitCode = 1;
  }
}
