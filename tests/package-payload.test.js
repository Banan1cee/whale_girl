'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { documents, plan, stage, verifyDocuments } = require('../scripts/package-payload');

const root = path.resolve(__dirname, '..');

test('each platform package declares only its required help and legal documents', () => {
  const windows = documents('windows');
  for (const file of ['docs/插件免责声明.md', 'docs/插件下载指南.md', 'docs/插件市场规范.md', 'docs/NOTICE.md', 'docs/PRIVACY.md']) {
    assert.ok(windows.includes(file), file);
  }
  for (const file of ['docs/BUGS.md', 'docs/CHANGELOG.md', 'docs/记忆系统.md', 'docs/打包与签名.md', 'docs/README.en.md']) {
    assert.ok(!windows.includes(file), file);
  }
  assert.ok(documents('linux-server').includes('docs/linux-deployment.md'));
  assert.ok(!documents('linux-server').some(file => file.endsWith('CHANGELOG.md')));
  assert.ok(!documents('docker').some(file => file.endsWith('CHANGELOG.md')));
  assert.ok(!documents('docker').some(file => file.startsWith('docs/插件')));
  assert.throws(() => documents('macos'), /未知安装包类型/);
});

test('platform payload plans include runtime dependencies and exclude other systems', () => {
  const windows = new Set(plan('windows').map(file => file.target));
  assert.ok(windows.has('docs/插件免责声明.md'));
  assert.ok(!windows.has('docs/记忆系统.md'));
  assert.ok(!windows.has('bridge_linux/cli.py'));
  assert.ok(!windows.has('tools/remote-console/linux-adapter.js'));

  for (const profile of ['linux-server', 'linux-desktop', 'docker']) {
    const payload = new Set(plan(profile).map(file => file.target));
    for (const file of ['server.js', 'src/app.js', 'bridge_linux/cli.py', 'linux/bin/whale-linux',
      'linux/scripts/plugin-manager.js', 'scripts/check-platform-update.js', 'scripts/migrate-memory.js',
      'tools/remote-console/linux-adapter.js', 'installer/linux/selkies/start.sh',
      'installer/linux/selkies/install.sh', 'installer/linux/verify-runtime.py', 'config/plugin-contract.json']) {
      assert.ok(payload.has(file), `${profile} missing ${file}`);
    }
    assert.ok(payload.has('bridge/ffmpeg_runtime.py'));
    for (const file of ['bridge/voice_media.py', 'bridge/voice_policy.py', 'bridge_linux/voice_delivery.py',
      'bridge_linux/voice_tests.py', 'bridge_linux/voice_host.py', 'bridge_linux/voice_settings.py',
      'launcher_flutter/scripts/linux-reset.cjs', 'launcher_flutter/scripts/diagnostic-report.cjs']) {
      assert.equal(payload.has(file), profile === 'linux-desktop', profile + ' ' + file);
    }
    for (const removed of ['assets/slang.txt', 'assets/abbrev.txt']) {
      assert.ok(!payload.has(removed), profile + ' still bundles ' + removed);
      assert.ok(!fs.existsSync(path.join(root, removed)), removed);
    }
    assert.ok(!payload.has('bridge/__main__.py'));
    assert.ok(!payload.has('vendor/wechatauto/README.md'));
    assert.ok(!payload.has('scripts/release-check.js'));
  }
  assert.ok(!new Set(plan('docker').map(file => file.target)).has('WhaleLauncher.exe'));
  assert.ok(new Set(plan('linux-desktop').map(file => file.target)).has('launcher_flutter/scripts/local-stickers.cjs'));
});

test('Windows document staging rejects missing or extra document files', t => {
  const target = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-package-payload-'));
  t.after(() => fs.rmSync(target, { recursive: true, force: true }));
  const docs = path.join(target, 'docs');
  fs.mkdirSync(docs);
  const expected = documents('windows').map(file => path.basename(file));
  expected.push('LICENSE');
  for (const file of expected) fs.writeFileSync(path.join(docs, file), 'fixture');
  assert.equal(verifyDocuments('windows', target).documents, expected.length);
  fs.writeFileSync(path.join(docs, 'BUGS.md'), 'not for release');
  assert.throws(() => verifyDocuments('windows', target), /白名单不一致/);
});

test('staging produces the exact Windows document allowlist and rejects overlapping paths', t => {
  const target = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-package-payload-'));
  t.after(() => fs.rmSync(target, { recursive: true, force: true }));
  const docs = path.join(target, 'payload');
  assert.equal(stage('windows', docs, root).documents, documents('windows').length);
  assert.equal(verifyDocuments('windows', docs).documents, documents('windows').length + 1);
  assert.throws(() => stage('windows', path.join(root, 'not-a-payload')), /不可重叠/);
});

test('Linux server stage contains only Linux runtime files and its documentation allowlist', t => {
  const target = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-linux-server-payload-'));
  t.after(() => fs.rmSync(target, { recursive: true, force: true }));
  const result = stage('linux-server', path.join(target, 'payload'), root);
  assert.equal(result.documents, documents('linux-server').length);
  const payload = path.join(target, 'payload');
  const markdown = fs.readdirSync(path.join(payload, 'docs'), { recursive: true })
    .filter(file => String(file).endsWith('.md'))
    .map(file => 'docs/' + String(file).replaceAll('\\', '/'))
    .sort();
  assert.deepEqual(markdown, documents('linux-server').sort());
  assert.deepEqual(fs.readdirSync(path.join(payload, 'bridge')), ['ffmpeg_runtime.py']);
  for (const absent of ['vendor', 'runtime', 'launcher_flutter', 'tests', 'docs/CHANGELOG.md', 'docs/插件免责声明.md']) {
    assert.equal(fs.existsSync(path.join(payload, absent)), false, absent);
  }
  assert.equal(fs.existsSync(path.join(payload, 'linux/bin/whale-linux')), true);
  assert.equal(fs.existsSync(path.join(payload, 'bridge_linux/supervisor.py')), true);
  assert.equal(fs.existsSync(path.join(payload, 'tools/remote-console/linux-adapter.js')), true);
});

test('Linux desktop 暂存包按 XDG 导入、备份、恢复，列举与导出无需写入安装目录', t => {
  const { spawnSync } = require('node:child_process');
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-desktop-memory-'));
  const payload = path.join(temporary, 'payload');
  t.after(() => {
    if (process.platform === 'linux' && fs.existsSync(payload)) fs.chmodSync(payload, 0o755);
    fs.rmSync(temporary, { recursive: true, force: true, maxRetries: 5 });
  });
  stage('linux-desktop', payload, root);
  const workspace = path.join(temporary, 'workspace');
  fs.mkdirSync(workspace);
  const env = { ...process.env, WHALE_DATA_HOME: '', WHALE_CONFIG_HOME: path.join(workspace, 'cfg'),
    XDG_DATA_HOME: path.join(workspace, 'xdg') };
  // 非 root 的 Linux 作业直接走只读安装路径。其他环境由单独设置的配置根触发 XDG 规则。
  if (process.platform === 'linux') {
    fs.chmodSync(payload, 0o555);
    try { fs.accessSync(payload, fs.constants.W_OK); } catch { env.WHALE_CONFIG_HOME = ''; }
  }
  const data = path.join(env.XDG_DATA_HOME, 'whale-girl');
  const permission = process.allowedNodeEnvironmentFlags.has('--permission') ? '--permission' : '--experimental-permission';
  const run = (...args) => {
    // Node 权限模式会禁用 fsync，修改数据的命令必须用正常进程验证写盘。
    const flags = ['import', 'restore', 'backup'].includes(args[0]) ? []
      : [permission, '--allow-fs-read=*', '--allow-fs-write=' + workspace];
    const result = spawnSync(process.execPath, [
      ...flags,
      'scripts/memory-tool.js', ...args,
    ], { cwd: payload, env, encoding: 'utf8', windowsHide: true, timeout: 10000 });
    assert.equal(result.status, 0, result.stderr + result.stdout);
    return result.stdout;
  };

  assert.deepEqual(JSON.parse(run('list', '--json')), []);
  const legacy = path.join(workspace, 'legacy.json');
  const exported = path.join(workspace, 'backup.json');
  const seed = id => fs.writeFileSync(legacy, JSON.stringify({ sessions: { [id]: { messages: [{ text: id, ts: 1 }] } } }));
  seed('first');
  assert.equal(JSON.parse(run('import', legacy, '--json')).messages, 1);
  run('backup');
  const [snapshot] = JSON.parse(run('list', '--json'));
  assert.equal(path.dirname(snapshot.file), path.join(data, 'backups'));
  assert.equal(snapshot.messages, 1);
  run('export', exported);
  const readMemory = file => JSON.parse(fs.readFileSync(file, 'utf8')).files.memory;
  assert.deepEqual(readMemory(exported), readMemory(snapshot.file));
  seed('second');
  assert.equal(JSON.parse(run('import', legacy, '--json')).imported, 1);
  assert.match(run('info'), /2 个聊天 \/ 2 条消息/);
  const original = fs.readFileSync(exported);
  fs.chmodSync(exported, 0o444);
  try { run('restore', exported); } finally { fs.chmodSync(exported, 0o600); }
  assert.deepEqual(fs.readFileSync(exported), original);
  assert.match(run('info'), /1 个聊天 \/ 1 条消息/);
  const restored = path.join(workspace, 'restored.json');
  run('export', restored);
  assert.deepEqual(readMemory(restored), readMemory(exported));
  assert.equal(fs.existsSync(path.join(payload, 'data')), false);
});
