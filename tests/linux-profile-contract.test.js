'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const ROOT = path.resolve(__dirname, '..');
const PYTHON = process.env.WHALE_TEST_PYTHON || (process.platform === 'win32' ? 'python' : 'python3');

test('profile conflict and environment precedence tests pass', () => {
  const result = spawnSync(PYTHON, [
    '-B', '-m', 'unittest', 'discover',
    '-s', 'tests',
    '-p', 'test_bridge_linux_contracts.py',
  ], {
    cwd: ROOT,
    env: { ...process.env, PYTHONPATH: ROOT },
    encoding: 'utf8',
    timeout: 30000,
  });
  assert.ifError(result.error);
  assert.equal(result.status, 0, result.stderr);
});

test('runtime contract freezes profiles and control actions', () => {
  const contract = require('../linux/runtime-contract.json');
  assert.deepEqual(Object.keys(contract.profiles).sort(),
    ['desktop', 'server-browser', 'server-headless']);
  for (const action of [
    'status', 'start', 'stop', 'restart-kernel', 'restart-bridge',
    'login-status', 'login-qr', 'backup-create', 'control-claim',
  ]) {
    assert.ok(contract.control.actions.includes(action), action);
  }
  assert.equal(contract.releaseEvidence.minimumLongRunHours, 168);
});
