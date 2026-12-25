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
