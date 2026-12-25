'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const { selectTestPython } = require('./helpers/test-python');

test('内核生成的图片任务和异常回复能被 Python 桥接正确识别', t => {
  const python = selectTestPython();
  if (!python) return t.skip('本机未提供 Python，跨语言接口检查未执行');
  const result = spawnSync(python, ['-B', '-m', 'unittest', 'discover', '-s', 'tests',
    '-p', 'test_bridge_module_contracts.py', '-v'], {
    cwd: path.resolve(__dirname, '..'), encoding: 'utf8', timeout: 60000,
    env: { ...process.env, PYTHONUTF8: '1', WHALE_TEST_NODE: process.execPath },
  });
  assert.ifError(result.error);
  assert.equal(result.status, 0, result.stdout + result.stderr);
  assert.match(result.stderr, /Ran 3 tests/);
  assert.doesNotMatch(result.stderr, /skipped|FAILED/);
});
