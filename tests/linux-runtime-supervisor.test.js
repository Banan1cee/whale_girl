'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const path = require('node:path');
const os = require('node:os');
const fs = require('node:fs');
const { spawnSync } = require('node:child_process');

const ROOT = path.resolve(__dirname, '..');
const PYTHON = process.env.WHALE_TEST_PYTHON || (process.platform === 'win32' ? 'python' : 'python3');

test('supervisor exposes component-level status without claiming a running process', () => {
  const runtime = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-supervisor-status-'));
  const script = [
    'import json',
    'from pathlib import Path',
    'from bridge_linux.supervisor import Supervisor',
    `s=Supervisor(Path(${JSON.stringify(ROOT)}), full_config={'linux': {'profile': 'server-headless'}})`,
    'print(json.dumps(s.status(), ensure_ascii=False))',
  ].join('\n');
  const result = spawnSync(PYTHON, ['-B', '-c', script], {
    cwd: ROOT,
    env: {
      ...process.env,
      WHALE_CONFIG_HOME: path.join(runtime, 'config'),
      WHALE_DATA_HOME: path.join(runtime, 'data'),
      XDG_RUNTIME_DIR: path.join(runtime, 'run'),
      PYTHONPATH: ROOT,
    },
    encoding: 'utf8',
    timeout: 20000,
  });
  assert.ifError(result.error);
  assert.equal(result.status, 0, result.stderr);
  const status = JSON.parse(result.stdout);
  assert.equal(status.profile, 'server-headless');
  assert.equal(status.overall, 'stopped');
  assert.equal(status.sessionMode, 'xvfb');
  assert.equal(status.control.autoAllowed, true);
});

test('attached desktop contract never gives supervisor ownership of WeChat', () => {
  const script = [
    'from pathlib import Path',
    'from bridge_linux.supervisor import Supervisor',
    `s=Supervisor(Path(${JSON.stringify(ROOT)}), full_config={'linux': {'profile': 'desktop'}})`,
    'assert s.config["wechat"]["mode"] == "attached"',
    'assert s.config["session"] == "host-x11"',
  ].join('\n');
  const result = spawnSync(PYTHON, ['-B', '-c', script], {
    cwd: ROOT,
    env: {
      ...process.env,
      DISPLAY: ':0',
      DBUS_SESSION_BUS_ADDRESS: 'unix:path=/tmp/bus',
      PYTHONPATH: ROOT,
    },
    encoding: 'utf8',
    timeout: 20000,
  });
  assert.ifError(result.error);
  assert.equal(result.status, 0, result.stderr);
});

test('supervisor lifecycle and runtime reload tests pass', () => {
  const result = spawnSync(PYTHON, [
    '-B', '-m', 'unittest', 'discover',
    '-s', 'tests',
    '-p', 'test_bridge_linux_supervisor.py',
  ], {
    cwd: ROOT,
    env: { ...process.env, PYTHONPATH: ROOT },
    encoding: 'utf8',
    timeout: 30000,
  });
  assert.ifError(result.error);
  assert.equal(result.status, 0, result.stderr);
});
