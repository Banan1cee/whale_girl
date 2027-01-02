'use strict';

const assert = require('node:assert/strict');
const test = require('node:test');
const childProcess = require('node:child_process');
const { EventEmitter } = require('node:events');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

// 伪装配入口，只捕获进程调用，不启动 Python、微信或加载真实配置。
async function capture(t, { platform, bundled }) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'wg-isolate-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const script = path.join(root, 'bridge', '__main__.py');
  const exe = path.join(root, 'runtime', 'python', 'python.exe');
  fs.mkdirSync(path.dirname(script), { recursive: true });
  fs.writeFileSync(script, '');
  if (bundled) {
    fs.mkdirSync(path.dirname(exe), { recursive: true });
    fs.writeFileSync(exe, '');
  }
  const calls = [];
  t.mock.method(childProcess, 'spawn', (file, args, { env, cwd, windowsHide }) => {
    calls.push({
      file, args, cwd, windowsHide, noUserSite: env.PYTHONNOUSERSITE,
      utf8: env.PYTHONUTF8, encoding: env.PYTHONIOENCODING,
    });
    const child = Object.assign(new EventEmitter(), { stdout: new EventEmitter(), stderr: new EventEmitter() });
    queueMicrotask(() => child.emit('close', 1));
    return child;
  });
  const modulePath = require.resolve('../src/services/wechat');
  delete require.cache[modulePath];
  t.after(() => { delete require.cache[modulePath]; });
  const { refreshWechatAccounts } = require(modulePath);
  const before = process.env.PYTHONNOUSERSITE;
  await refreshWechatAccounts({ config: { root }, logger: {} }, 5000, { platform });
  assert.equal(process.env.PYTHONNOUSERSITE, before);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].file, bundled ? exe : 'python');
  assert.equal(calls[0].cwd, root);
  assert.equal(calls[0].windowsHide, true);
  assert.equal(calls[0].utf8, '1');
  assert.equal(calls[0].encoding, 'utf-8');
  return { call: calls[0], script, before };
}

test('Windows 便携账号扫描禁用用户 site，保留无缓冲和 UTF-8', async t => {
  const { call, script } = await capture(t, { platform: 'win32', bundled: true });
  assert.deepEqual(call.args, ['-s', '-u', script, '--list-accounts']);
  assert.equal(call.noUserSite, '1');
});

test('源码回退到系统 Python 时不改变用户的依赖来源', async t => {
  const { call, script, before } = await capture(t, { platform: 'win32', bundled: false });
  assert.deepEqual(call.args, ['-u', script, '--list-accounts']);
  assert.equal(call.noUserSite, before);
});

test('Windows 语音宿主与桥接隔离策略一致，仍按 UTF-8 交换任务', () => {
  const platform = path.join(__dirname, '..', 'launcher_flutter', 'lib', 'platform');
  const voice = fs.readFileSync(path.join(platform, 'voice_host.dart'), 'utf8');
  assert.match(voice, /Process\.start\(\s*executable,\s*_linux\s*\?\s*\['-s', '-B', '-u', '-m', 'bridge_linux\.voice_host'\]\s*:\s*\['-s', '-u', script, root\]/);
  assert.match(voice, /'PYTHONNOUSERSITE': '1'/);
  assert.match(voice, /'PYTHONUTF8': '1'/);
  assert.match(voice, /'PYTHONIOENCODING': 'utf-8'/);
});
