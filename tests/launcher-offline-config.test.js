'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync } = require('node:child_process');
const { readSnapshot, saveLocalConfiguration } = require('../src/services/launcherSnapshot');

function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-offline-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true, maxRetries: 3 }));
  fs.mkdirSync(path.join(root, 'data'));
  return root;
}

test('离线主动评论只返回设置，不伪造运行状态或读取账号评论队列', t => {
  const root = fixture(t);
  fs.writeFileSync(path.join(root, 'data', 'config.json'), JSON.stringify({
    moments: { autoCommentMaxPerDay: 6, autoCommentUseImage: false },
  }));
  const snapshot = readSnapshot(root, {});
  const comments = snapshot['/api/moments/auto-comment'];
  assert.equal(comments.ok, true);
  assert.equal(comments.settings.maxPerDay, 6);
  assert.equal(comments.settings.useImage, false);
  assert.equal(comments.status, undefined);
  assert.equal(snapshot['/api/moments/comments/snapshot'], undefined);
});

test('离线保存不能误建已移走的配置，也不能转写另一份旧配置', async t => {
  const root = fixture(t);
  const primary = path.join(root, 'data', 'config.json');
  const legacy = path.join(root, 'config.json');
  const text = JSON.stringify({ log: { trace: false, traceRaw: false }, env: { autoDetect: false } });
  const request = { path: '/api/config', body: { patch: { 'log.level': 'warn' } } };
  const save = source => saveLocalConfiguration(root, { ...request, expectedConfigSource: source }, {});
  for (const source of ['primary', 'legacy']) {
    const file = source === 'primary' ? primary : legacy;
    const other = source === 'primary' ? legacy : primary;
    fs.writeFileSync(file, text);
    fs.renameSync(file, file + '.editing');
    assert.equal((await save(source)).ok, false);
    assert.equal(fs.existsSync(primary), false);
    assert.equal(fs.existsSync(legacy), false);
    fs.writeFileSync(other, '{}');
    const rejected = await save(source);
    assert.equal(rejected.ok, false);
    assert.match(rejected.error, /配置文件/);
    assert.equal(fs.readFileSync(other, 'utf8'), '{}');
    fs.unlinkSync(other);
    fs.renameSync(file + '.editing', file);
    const result = await save(source);
    assert.equal(result.ok, true);
    assert.equal(result.configSource, source);
    const stored = JSON.parse(fs.readFileSync(file, 'utf8'));
    assert.equal(stored.log.level, 'warn');
    assert.equal(stored.log.traceRaw, false);
    assert.equal(stored.env.autoDetect, false);
    fs.unlinkSync(file);
  }
});

test('离线子进程首次保存后报告配置来源，旧调用方不携带来源仍可使用', t => {
  const root = fixture(t);
  const configDir = path.join(root, 'custom-config');
  const script = require.resolve('../src/services/launcherSnapshot');
  const run = (args, body) => JSON.parse(execFileSync(process.execPath, [script, ...args], {
    cwd: root, encoding: 'utf8', timeout: 15000, input: body && JSON.stringify(body),
    env: { ...process.env, WHALE_DATA_HOME: path.join(root, 'data'), WHALE_CONFIG_HOME: configDir },
  }));
  const request = { path: '/api/config', body: { patch: { 'log.traceRaw': false } } };
  assert.equal(run(['--track-config']).configSource, null);
  const saved = run(['--save'], { ...request, expectedConfigSource: null });
  assert.equal(saved.ok, true);
  assert.equal(saved.configSource, 'primary');
  assert.equal(run(['--track-config']).configSource, 'primary');
  assert.equal(run([]).configSource, undefined);
  assert.equal(run(['--save'], request).configSource, undefined);
  const file = path.join(configDir, 'config.json');
  fs.renameSync(file, file + '.editing');
  const failed = run(['--save'], { ...request, expectedConfigSource: saved.configSource });
  assert.equal(failed.ok, false);
  assert.equal(fs.existsSync(file), false);
  assert.equal(fs.existsSync(path.join(root, 'data', '.data.lock')), false);
});

test('启动器判断离线后内核抢先取得锁，不得重复写入配置', t => {
  const root = fixture(t);
  const dataDir = path.join(root, 'data');
  const lock = require('../src/memory/dataLock').acquire({ dataDir, purpose: 'server' });
  const request = { path: '/api/config', body: { patch: { 'group.requireAt': false } } };
  const save = () => JSON.parse(execFileSync(process.execPath, [require.resolve('../src/services/launcherSnapshot'), '--save'], {
    cwd: root, encoding: 'utf8', timeout: 15000, input: JSON.stringify(request),
    env: { ...process.env, WHALE_DATA_HOME: dataDir, WHALE_CONFIG_HOME: root },
  }));
  try {
    assert.equal(save().ok, false);
    assert.equal(fs.existsSync(path.join(dataDir, 'config.json')), false);
  } finally {
    lock.releaseSync();
  }
  assert.equal(save().ok, true);
  assert.equal(fs.existsSync(path.join(dataDir, '.data.lock')), false);
});

function write(root, file, value) { fs.writeFileSync(path.join(root, file), JSON.stringify(value)); }

test('离线手动绑定只接受已识别的微信账号，错误输入保留原账号', async (t) => {
  const root = fixture(t);
  const dbDir = path.join(root, 'fake');
  const account = 'wxid_aaaa1111_cedb';
  const storage = path.join(dbDir, account, 'db_storage', 'message');
  fs.mkdirSync(storage, { recursive: true });
  fs.writeFileSync(path.join(storage, 'message_0.db'), 'fixture');
  write(root, 'data/config.json', { wechat: { dbDir } });
  const bind = value => saveLocalConfiguration(root, {
    path: '/api/wechat/account', body: { account: value },
  }, {});
  assert.equal((await bind(account)).current, account);
  const snapshot = () => JSON.parse(execFileSync(process.execPath,
    [require.resolve('../src/services/launcherSnapshot'), '--accounts'], { cwd: root }));
  const cached = snapshot();
  assert.equal(cached.accounts[0].wxid, 'wxid_aaaa1111');
  assert.equal(cached.accounts[0].active, true);
  assert.equal(cached.live, null);
  fs.mkdirSync(path.join(dbDir, 'wxid_aaaa1111_beef', 'db_storage'), { recursive: true });
  assert.equal((await bind('wxid_aaaa1111')).ok, false);
  assert.equal(snapshot().current, account);
  assert.equal((await bind('unknown')).ok, false);
  assert.equal(readSnapshot(root, {})['/api/config'].config.wechat.account, account);
  assert.equal((await bind('')).wanted, '');
});

test('未启动内核也能读取保存的人设、模型、高级选项及提醒，且不会改写或迁移数据', (t) => {
  const root = fixture(t);
  write(root, 'config.json', { persona: { name: '本地名字', ownerName: '本地称呼' },
    deepseek: { temperature: 1.15, apiKey: 'test-offline-key' },
    wechat: { quoteReply: true, accountGuard: false }, group: { requireAt: false } });
  write(root, 'data/settings.json', { provider: 'custom', model: 'test-model', baseUrl: 'http://127.0.0.1:19191/v1', temperature: 1.25 });
  write(root, 'data/persona.json', { personality: '保存的性格', privateMaxChars: 188 });
  const files = ['config.json', 'data/settings.json', 'data/persona.json'];
  const before = files.map((f) => fs.readFileSync(path.join(root, f), 'utf8'));
  const snapshot = readSnapshot(root, {});
  assert.equal(snapshot['/api/persona'].persona.name, '本地名字');
  assert.equal(snapshot['/api/persona'].persona.personality, '保存的性格');
  assert.equal(snapshot['/api/persona'].persona.privateMaxChars, 188);
  assert.equal(snapshot['/api/settings'].model, 'test-model');
  assert.equal(snapshot['/api/settings'].userName, '本地称呼');
  assert.equal(snapshot['/api/config'].config.wechat.accountGuard, false);
  assert.equal(Object.hasOwn(snapshot['/api/config'].config.wechat, 'quoteReply'), false);
  assert.equal(snapshot['/api/config'].config.group.requireAt, false);
  assert.ok(snapshot['/api/features'].features.length > 0);
  assert.equal(snapshot['/api/reminders'].ok, true);
  assert.ok(!JSON.stringify(snapshot).includes('test-offline-key'));
  assert.deepEqual(files.map((f) => fs.readFileSync(path.join(root, f), 'utf8')), before);
  assert.deepEqual(fs.readdirSync(path.join(root, 'data')).sort(), ['persona.json', 'settings.json']);
});

test('首次打开无配置文件时回填出厂默认值而不生成运行时数据', (t) => {
  const root = fixture(t);
  const snapshot = readSnapshot(root, {});
  assert.ok(snapshot['/api/persona'].persona.name.length > 0);
  assert.ok(snapshot['/api/settings'].providers.deepseek);
  assert.equal(snapshot['/api/settings'].mock, true, '未配 Key 的演示兜底保留');
  assert.deepEqual(fs.readdirSync(root).sort(), ['data']);
  assert.deepEqual(fs.readdirSync(path.join(root, 'data')), []);
});

test('短进程只输出有效配置 JSON，不启动聊天服务；配置变化后重读可见', (t) => {
  const root = fixture(t);
  const script = path.resolve(__dirname, '../src/services/launcherSnapshot.js');
  const read = () => JSON.parse(execFileSync(process.execPath, [script], { cwd: root, encoding: 'utf8', timeout: 15000 }));
  write(root, 'config.json', { persona: { name: '第一次打开' } });
  assert.equal(read()['/api/persona'].persona.name, '第一次打开');
  write(root, 'config.json', { persona: { name: '重新打开' } });
  assert.equal(read()['/api/persona'].persona.name, '重新打开');
  assert.equal(fs.existsSync(path.join(root, 'data/server-port.txt')), false);
});

test('停着内核也能预览并应用刚启用的人设包，停用后无法再次预览', (t) => {
  const root = fixture(t);
  const script = path.resolve(__dirname, '../src/services/launcherSnapshot.js');
  const id = 'market-gentle';
  const run = (args, input) => JSON.parse(execFileSync(process.execPath, [script, ...args], {
    cwd: root, encoding: 'utf8', timeout: 15000, input,
  }));
  const preview = () => run(['--preview-preset', id]);
  assert.equal(preview().ok, false);
  fs.mkdirSync(path.join(root, 'data/plugins'));
  write(root, 'data/plugins/gentle.persona.json', { schemaVersion: 1, name: '温和人设', version: '1.0.0',
    personaName: '小鱼', personality: '沉静', customPrompt: '' });
  assert.equal(preview().patch.name, '小鱼');
  assert.ok(run([])['/api/persona/presets'].presets.some(p => p.id === id));
  assert.equal(run(['--save'], JSON.stringify({ path: '/api/persona/preset', body: { id } })).ok, true);
  assert.equal(run([])['/api/persona'].persona.sourcePreset, id);
  fs.unlinkSync(path.join(root, 'data/plugins/gentle.persona.json'));
  assert.equal(preview().ok, false);
  assert.ok(!run([])['/api/persona/presets'].presets.some(p => p.id === id));
  assert.equal(fs.existsSync(path.join(root, 'data/server-port.txt')), false);
});


test('offline saves persist model, persona and Moments settings without launching the service', (t) => {
  const root = fixture(t);
  const script = path.resolve(__dirname, '../src/services/launcherSnapshot.js');
  const save = (path, body) => JSON.parse(execFileSync(process.execPath, [script, '--save'], {
    cwd: root, encoding: 'utf8', timeout: 15000, input: JSON.stringify({ path, body }),
  }));
  for (const [route, body] of [
    ['/api/config', { patch: { 'group.requireAt': false, wechat: { quoteReply: true } } }],
    ['/api/settings', { provider: 'custom', model: 'offline-model', baseUrl: 'http://127.0.0.1:19191/v1' }],
    ['/api/persona', { name: '离线人设' }],
    ['/api/moments/publish-settings', { featureEnabled: true, enabled: false, withImage: true, interval: 8, maxPerDay: 2 }],
  ]) {
    const result = save(route, body);
    assert.equal(result.ok, true, result.error);
  }
  assert.equal(save('/api/moments/publish-test', { confirm: true }).ok, false);
  assert.equal(save('/api/moments/publish-settings', { featureEnabled: true, enabled: true }).ok, false);
  const snapshot = readSnapshot(root, {});
  assert.equal(snapshot['/api/config'].config.group.requireAt, false);
  const stored = JSON.parse(fs.readFileSync(path.join(root, 'data/config.json'), 'utf8'));
  assert.equal(stored.wechat?.quoteReply, undefined);
  assert.equal(snapshot['/api/settings'].model, 'offline-model');
  assert.equal(snapshot['/api/persona'].persona.name, '离线人设');
  assert.equal(snapshot['/api/moments/publish-settings'].interval, 8);
  assert.equal(snapshot['/api/moments/publish-settings'].enabled, false);
  assert.equal(fs.existsSync(path.join(root, 'data/server-port.txt')), false);
});


test('首次离线读取和保存沿用内核出厂模板，不重写已有配置或在读取时落盘', async t => {
  const root = fixture(t);
  fs.mkdirSync(path.join(root, 'config'));
  const template = require('../config/config.example.json');
  write(root, 'config/config.example.json', template);
  const env = { WHALE_DATA_HOME: path.join(root, 'data'), WHALE_CONFIG_HOME: path.join(root, 'settings') };
  const file = path.join(env.WHALE_CONFIG_HOME, 'config.json');
  const read = () => readSnapshot(root, env)['/api/config'].config;
  const first = read();
  assert.equal(first.chat.privateMaxChars, template.chat.privateMaxChars);
  assert.equal(first.chat.historyTurns, template.chat.historyTurns);
  assert.equal(first.chat.groupHistoryTurns, template.chat.groupHistoryTurns);
  assert.equal(first.wechat.pipelineQueueLimit, template.wechat.pipelineQueueLimit);
  assert.equal(first.wechat.linuxSendEnabled, false);
  assert.equal(fs.existsSync(file), false);
  const save = () => saveLocalConfiguration(root, {
    path: '/api/config', body: { patch: { 'reminder.maxPerDay': 3 } },
  }, env);
  assert.equal((await save()).ok, true);
  assert.equal(read().chat.historyTurns, first.chat.historyTurns);
  const onDisk = () => JSON.parse(fs.readFileSync(file));
  assert.equal(onDisk().wechat.pipelineQueueLimit, template.wechat.pipelineQueueLimit);
  assert.equal(onDisk().reminder.maxPerDay, 3);
  write(root, 'settings/config.json', { chat: { historyTurns: 42 } });
  assert.equal((await save()).ok, true);
  assert.equal(read().chat.historyTurns, 42);
  assert.equal(onDisk().wechat, undefined);
});
