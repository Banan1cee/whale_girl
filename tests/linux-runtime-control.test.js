'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const ROOT = path.resolve(__dirname, '..');
const PYTHON = process.env.WHALE_TEST_PYTHON || (process.platform === 'win32' ? 'python' : 'python3');

test('manual control lease and recovery tests pass', () => {
  const result = spawnSync(PYTHON, [
    '-B', '-m', 'unittest', 'discover',
    '-s', 'tests',
    '-p', 'test_bridge_linux_runtime_control.py',
  ], {
    cwd: ROOT,
    env: { ...process.env, PYTHONPATH: ROOT },
    encoding: 'utf8',
    timeout: 30000,
  });
  assert.ifError(result.error);
  assert.equal(result.status, 0, result.stderr);
});
