'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { collect } = require('../launcher_flutter/scripts/diagnostic-report.cjs');

test('离线配置自检失败保留退出码和步骤，不输出异常中的配置值', () => {
  const { spawnSync } = require('node:child_process');
  const result = spawnSync(process.execPath, ['-e', `
    require('./src/services/launcherSnapshot').readSnapshot = () => { throw Error('private-fixture-value'); };
    require('./launcher_flutter/scripts/test-local-configuration.cjs');
  `], { cwd: path.resolve(__dirname, '..'), encoding: 'utf8' });
  assert.ifError(result.error);
  assert.equal(result.status, 1);
  assert.match(result.stderr, /离线配置自检失败.*读取配置/);
  assert.doesNotMatch(result.stdout + result.stderr, /private-fixture-value/);
});

test('Flutter diagnostic export redacts settings and session logs and keeps raw traces opt-in', t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-diagnostic-test-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const data = path.join(root, 'data');
  const traces = path.join(data, 'trace/raw');
  fs.mkdirSync(traces, { recursive: true });
  const credential = ['example', 'diagnostic', 'credential'].join('-');
  fs.writeFileSync(path.join(data, 'settings.json'), JSON.stringify({
    apiKey: credential, model: 'example-model',
  }));
  fs.writeFileSync(path.join(traces, 'sample.json'), '{"decision":"fixture"}');
  const logs = `model call failed with key ${credential}`;

  const { files } = collect(root, { logs });
  assert.deepEqual(JSON.parse(files['settings-redacted.json']), {
    apiKey: '***', model: 'example-model',
  });
  assert.equal(files['logs/launcher-session.log'], 'model call failed with key ***');
  assert.equal(Object.hasOwn(files, 'trace/raw/sample.json'), false);
  assert.equal(collect(root, { includeRaw: true }).files['trace/raw/sample.json'],
    '{"decision":"fixture"}');
});

test('Linux 诊断遵循启动器显式配置和数据目录，排除其他实例并脱敏运行日志', t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-diag-linux-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const data = path.join(root, '运行 数据'), config = path.join(root, '设置');
  fs.mkdirSync(path.join(data, 'logs'), { recursive: true });
  fs.mkdirSync(config);
  fs.writeFileSync(path.join(root, 'config.json'), '{"instance":"unrelated"}');
  fs.writeFileSync(path.join(config, 'config.json'), '{"instance":"current","apiKey":"test-value-private-123"}');
  fs.writeFileSync(path.join(data, 'settings.json'), '{"model":"fixture-model"}');
  for (const file of ['linux-kernel.log', 'wechat-linux-bridge.log', 'linux-supervisor.log']) {
    fs.writeFileSync(path.join(data, 'logs', file), 'test-value-private-123 /home/test-user/path ready');
  }
  const { files } = collect(root, {}, { WHALE_DATA_HOME: data, WHALE_CONFIG_HOME: config });
  assert.match(files['config-redacted.json'], /current/);
  assert.match(files['settings-redacted.json'], /fixture-model/);
  assert.doesNotMatch(JSON.stringify(files), /unrelated|test-value-private-123|test-user/);
  assert.match(files['logs/current/linux-kernel.log'], /ready/);
  assert.match(files['logs/current/wechat-linux-bridge.log'], /ready/);
  assert.match(files['logs/current/linux-supervisor.log'], /ready/);
});

test('导出报告隐藏非标准安装目录、XDG 和自定义运行目录，保留有用的文件名', t => {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-diag-paths-'));
  t.after(() => fs.rmSync(base, { recursive: true, force: true }));
  const root = path.join(base, '安装 目录');
  const env = {
    HOME: path.join(base, '个人 空间'),
    XDG_RUNTIME_DIR: path.join(base, '本地会话'),
    WHALE_CONFIG_HOME: path.join(base, '个人配置'),
    WHALE_DATA_HOME: path.join(base, '用户数据'),
  };
  fs.mkdirSync(path.join(env.WHALE_DATA_HOME, 'logs'), { recursive: true });
  fs.writeFileSync(path.join(env.WHALE_DATA_HOME, 'logs', 'linux-kernel.log'),
    path.join(env.WHALE_DATA_HOME, 'store.json'));
  const { files } = collect(root, {
    status: { executable: path.join(root, 'runtime', 'node') },
    doctor: [path.join(env.WHALE_CONFIG_HOME, 'config.json'), path.join(env.HOME, 'snapshot')].join('\n'),
    logs: 'root=' + root + '\nruntime=' + path.join(env.XDG_RUNTIME_DIR, 'runtime.sock'),
  }, env);
  const packed = JSON.stringify(files);
  assert.doesNotMatch(packed, /whale-diag-paths-|安装 目录|个人 空间|本地会话|个人配置|用户数据/);
  for (const suffix of ['node', 'store.json', 'runtime.sock', 'config.json', 'snapshot']) {
    assert.ok(packed.includes(suffix));
  }
  assert.ok(JSON.parse(files['status-redacted.json']).executable.endsWith('node'));
});
