'use strict';

/**
 * 命令行记忆工具（可用 --data <目录> 显式指定数据根）：
 *
 *   node scripts/memory-tool.js list              列出已有快照
 *   node scripts/memory-tool.js backup            在数据目录的 backups 下创建快照
 *   node scripts/memory-tool.js export <文件>     导出到指定位置（比如桌面）
 *   node scripts/memory-tool.js restore <文件>    从备份文件恢复（会先备份当前记忆）
 *   node scripts/memory-tool.js import <文件>     把 3.x 旧记忆（store.json / memory.json / 旧备份包）灌进 v2
 *   node scripts/memory-tool.js info              看一眼现在有多少记忆
 */
const fs = require('node:fs');
const path = require('node:path');
const { parseArgs } = require('node:util');
const { resolveRuntimePaths } = require('../src/infra/platform');
const backup = require('../src/memory/backup');
const migrate = require('./migrate/import-4.0');
const { ChatStore } = require('../src/memory/chatStore');
const dataLock = require('../src/memory/dataLock');
const { describeError } = require('../src/infra/errors');

// 旧端口可能已被别的进程复用。只有持有内核共用的数据锁才能修改该目录。
function withDataLock(dataDir, purpose, action) {
  let lock;
  try {
    lock = dataLock.acquire({ dataDir, purpose });
  } catch (err) {
    const label = { backup: '备份', import: '导入', restore: '恢复' }[purpose];
    console.error('不能' + label + '：无法独占数据目录，未写入记忆。');
    throw err;
  }
  try { return action(); } finally { lock.releaseSync(); }
}

// ChatStore 的默认初始化会创建目录，load 结束还会重写 manifest。预览只能读。
class PreviewChatStore extends ChatStore {
  init() { this.load(); }
  _refreshManifestStats() {}
}

function importSessions(paths, loaded, dryRun) {
  if (!dryRun) backup.writeSnapshot(paths, 'before-import');
  const Store = dryRun ? PreviewChatStore : ChatStore;
  const chatStore = new Store({ dir: path.join(paths.dataDir, 'memory') });
  try {
    return migrate.migrateSessions({
      chatStore,
      sessions: loaded.sessions,
      sourceName: loaded.name + '（' + loaded.format + '）',
      dryRun,
    });
  } finally {
    if (!dryRun) chatStore.close();
  }
}

function fmtTime(d) {
  const t = new Date(d);
  const p = (n) => String(n).padStart(2, '0');
  return `${t.getFullYear()}-${p(t.getMonth() + 1)}-${p(t.getDate())} ${p(t.getHours())}:${p(t.getMinutes())}`;
}

function main() {
  const { values, positionals } = parseArgs({
    allowPositionals: true,
    options: {
      data: { type: 'string', multiple: true },
      json: { type: 'boolean' },
      secrets: { type: 'boolean' },
      'dry-run': { type: 'boolean' },
    },
  });
  const [cmd = 'info', arg] = positionals;
  const { json: asJson, secrets: withSecrets = false, 'dry-run': dryRun = false } = values;
  if (values.data && (values.data.length !== 1 || !values.data[0].trim())) {
    throw new Error('--data 需要指定一个非空数据目录');
  }
  if (dryRun && cmd !== 'import') throw new Error('--dry-run 仅支持 import');
  if (positionals.length > 2) throw new Error('只能指定一个文件');
  const env = values.data ? { ...process.env, WHALE_DATA_HOME: values.data[0] } : process.env;
  const paths = resolveRuntimePaths(path.resolve(__dirname, '..'), env);

  if (cmd === 'list') {
    const items = backup.listBackups(paths);
    if (asJson) {
      // 给启动器「恢复记忆」读的：只给元数据，不带正文
      console.log(JSON.stringify(items.map((it) => ({
        name: it.name, file: it.file, size: it.size, mtime: it.mtime,
        sessions: it.sessions, messages: it.messages, notes: it.notes,
      }))));
      return 0;
    }
    if (!items.length) {
      console.log('还没有快照。先跑一次 backup，或者启动一次服务（会自动留一份）。');
      return 0;
    }
    console.log('已有快照（新 → 旧）：');
    for (const it of items) {
      console.log(`  ${it.name}  ${fmtTime(it.mtime)}  ${it.sessions} 个聊天 / ${it.messages} 条消息 / ${it.notes} 条偏好`);
    }
    return 0;
  }

  if (cmd === 'info') {
    const b = backup.collect(paths);
    const s = backup.summarize(b);
    console.log(`当前记忆：${s.sessions} 个聊天 / ${s.messages} 条消息 / ${s.notes} 条偏好`);
    console.log(`数据目录：${path.join(paths.dataDir, 'memory')}`);
    return 0;
  }

  if (cmd === 'backup') {
    const file = withDataLock(paths.dataDir, 'backup', () => backup.writeSnapshot(paths, 'manual'));
    if (!file) {
      console.log('还没有任何记忆，不用备份。');
      return 0;
    }
    console.log('已备份：' + file);
    return 0;
  }

  if (cmd === 'export') {
    if (!arg) {
      console.error('用法：node scripts/memory-tool.js export <目标文件> [--secrets]');
      return 1;
    }
    const dest = path.resolve(arg);
    const info = backup.exportTo(paths, dest, { withSecrets });
    console.log(`已导出：${info.file}`);
    console.log(`内容：${info.sessions} 个聊天 / ${info.messages} 条消息 / ${info.notes} 条偏好`);
    console.log(withSecrets ? '（这次连 Key 一起导出了，别发给别人）' : '（已自动去掉 API Key，可以放心发人；要连 Key 一起带走加 --secrets）');
    console.log('换电脑或重装后，用 restore 把这个文件放回去就行。');
    return 0;
  }

  if (cmd === 'import') {
    if (!arg) {
      console.error('用法：node scripts/memory-tool.js import <store.json|memory.json|旧备份包> [--dry-run]');
      return 1;
    }
    const file = path.resolve(arg);
    if (!fs.existsSync(file)) {
      console.error('找不到文件：' + file);
      return 1;
    }
    const loaded = migrate.readSessionsFile(file);
    if (!loaded) {
      console.error('认不出这个文件（要 3.x 的 store.json / memory.json，或旧版备份包）：' + file);
      return 1;
    }
    const report = dryRun
      ? importSessions(paths, loaded, true)
      : withDataLock(paths.dataDir, 'import', () => importSessions(paths, loaded, false));
    if (asJson) {
      console.log(JSON.stringify({ file, format: loaded.format, dryRun, ...report }, null, 2));
      return 0;
    }
    const verb = dryRun ? '将导入' : '已导入';
    console.log(`${verb}：${report.imported} 个新聊天 / ${report.merged} 个已有聊天合并 / ${report.unchanged} 个没有变化 / ${report.skipped} 个跳过`);
    console.log(`实际${dryRun ? '会补' : '补进'}：${report.messages} 条消息 / ${report.notes} 条偏好`);
    for (const item of report.plan.slice(0, 20)) {
      const tag = item.imported ? '新增' : item.unchanged ? '无变化' : '合并';
      const detail = `+${item.messages} 条消息 / +${item.notes} 条偏好`;
      console.log(`  ${tag}  ${item.chatId}  ${detail}  现在共 ${item.totalMessages} 条`);
    }
    if (report.plan.length > 20) console.log(`  …还有 ${report.plan.length - 20} 个聊天`);
    if (dryRun) console.log('这是 dry-run：什么都没写。去掉 --dry-run 才会真的导入。');
    else console.log('导入前的记忆已另存到 ' + backup.backupDir(paths) + '（当时没有记忆就跳过）。旧文件本身没有改动。');
    return 0;
  }

  if (cmd === 'restore') {
    if (!arg) {
      console.error('用法：node scripts/memory-tool.js restore <备份文件>');
      return 1;
    }
    const file = path.resolve(arg);
    if (!fs.existsSync(file)) {
      console.error('找不到文件：' + file);
      return 1;
    }
    const info = withDataLock(paths.dataDir, 'restore', () => backup.restoreFromFile(paths, file));
    console.log('已恢复：' + info.restored.join('、'));
    console.log(`现在有 ${info.sessions} 个聊天 / ${info.messages} 条消息 / ${info.notes} 条偏好`);
    console.log(info.snapshotCreated
      ? '恢复前的旧记忆已另存到 ' + backup.backupDir(paths) + '，可用 restore 回退。'
      : '没有需要覆盖的旧记忆，无需创建恢复前快照。');
    return 0;
  }

  console.error('未知命令：' + cmd);
  console.error('可用：[--data <目录>] list / info / backup / export <文件> / restore <文件> / import <文件> [--dry-run]');
  return 1;
}

try {
  process.exitCode = main();
} catch (err) {
  console.error('出错了：' + describeError(err));
  process.exitCode = 1;
}
