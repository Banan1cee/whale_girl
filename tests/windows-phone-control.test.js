'use strict';

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { createHash, randomBytes } = require('node:crypto');
const fs = require('node:fs');
const { once } = require('node:events');
const { spawn, spawnSync } = require('node:child_process');
const os = require('node:os');
const net = require('node:net');
const path = require('node:path');

const windows = { skip: process.platform !== 'win32', timeout: 45000 };
const hex = size => randomBytes(size).toString('hex').toUpperCase();

async function fixture(t, parent = os.tmpdir()) {
  const root = fs.mkdtempSync(path.join(parent, 'wg-phone-'));
  const local = path.join(root, 'local');
  const directory = path.join(local, 'WhaleGirlRemoteConsole');
  const prior = process.env.LOCALAPPDATA;
  process.env.LOCALAPPDATA = local;
  t.after(() => {
    if (prior === undefined) delete process.env.LOCALAPPDATA;
    else process.env.LOCALAPPDATA = prior;
    fs.rmSync(root, { recursive: true, force: true });
  });
  fs.mkdirSync(directory, { recursive: true });
  const modulePath = path.join(root, 'remote-console', 'launcher-control.js');
  fs.mkdirSync(path.dirname(modulePath));
  fs.copyFileSync(require.resolve('../tools/remote-console/launcher-control'), modulePath);
  const { launcherControl, appRoot } = require(modulePath);
  assert.equal(appRoot, root);
  const id = createHash('sha256').update(root.toUpperCase()).digest('hex').toUpperCase();
  const pipe = 'whale-launcher-' + id + '-' + hex(16);
  const key = hex(32);
  const file = path.join(directory, 'launcher-' + id + '.json');
  const register = fields => fs.writeFileSync(file, JSON.stringify({ key, ...fields }));
  const requests = [];
  const server = net.createServer(socket => {
    let text = '';
    socket.setEncoding('utf8');
    socket.on('error', () => {});
    socket.on('data', chunk => {
      text += chunk;
      if (!text.includes('\n')) return;
      if (!text.startsWith(key + ' ')) return socket.destroy();
      const request = JSON.parse(text.slice(65));
      requests.push(request);
      socket.end(JSON.stringify(server.reply ?? { ok: true, pid: request.payload?.pid }));
    });
  });
  server.listen('\\\\.\\pipe\\' + pipe);
  await once(server, 'listening');
  t.after(() => server.close());
  register({ pipe });
  return { root, pipe, key, server, launcherControl, register, requests };
}

async function tcpTrap(t) {
  let connections = 0;
  const server = net.createServer(socket => {
    connections++;
    socket.on('error', () => {});
    socket.end('{"ok":true}');
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  t.after(() => server.close());
  return { port: server.address().port, hits: () => connections };
}

test('手机控制只向本安装目录的本机管道发送白名单操作和有界帧', windows, async t => {
  const { launcherControl, requests, server } = await fixture(t);
  await assert.rejects(launcherControl('stop-owned-kernel', { pid: 123 }), /未知操作/);
  await assert.rejects(launcherControl('kernel-request', { method: 'GET', path: '/api/config/reset' }), /不允许/);
  await assert.rejects(launcherControl('diagnostics', { data: 'x'.repeat(150 * 1024) }), /内容过长/);
  assert.equal(requests.length, 0);
  assert.deepEqual(await launcherControl('diagnostics', { text: '合成数据' }), { ok: true });
  assert.deepEqual(requests, [{ action: 'diagnostics', payload: { text: '合成数据' } }]);
  server.reply = { ok: true, data: 'x'.repeat(512 * 1024) };
  await assert.rejects(launcherControl('diagnostics'), /返回内容过长/);
  assert.equal((await launcherControl('kernel-request', { method: 'GET', path: '/api/status' })).ok, true);
});

test('手机控制拒绝远端、跨目录、无效和过期管道，不向旧端口重放', windows, async t => {
  const { pipe, launcherControl, register, requests } = await fixture(t);
  const trap = await tcpTrap(t);
  for (const invalid of [null, '', '\\\\remote\\pipe\\' + pipe, pipe + '\\extra',
    'whale-launcher-' + hex(32) + '-' + hex(16), pipe.slice(0, -32) + hex(16)]) {
    register({ pipe: invalid, port: trap.port });
    await assert.rejects(launcherControl('stop'));
  }
  register({ pipe: pipe.slice(0, -32) + hex(16) });
  await assert.rejects(launcherControl('stop'), /无法连接/);
  assert.equal(trap.hits(), 0);
  assert.equal(requests.length, 0);
});

function stopFixture(root) {
  const script = path.join(root, 'stop-all.ps1');
  fs.copyFileSync(path.resolve(__dirname, '../scripts/stop-all.ps1'), script);
  const runner = path.join(root, 'test-stop.ps1');
  // 所有进程都来自夹具。即使拒绝路径回归也不允许调用系统终止命令。
  fs.writeFileSync(runner, '\uFEFF' + String.raw`
$global:queries = 0
function Get-CimInstance {
  $global:queries++
  if ($global:queries -eq 1 -or $env:FIXTURE_STILL_RUNNING -eq '1') {
    [pscustomobject]@{ Name = 'node.exe'; ProcessId = 987654
      CommandLine = 'node.exe "' + (Join-Path $PSScriptRoot 'server.js') + '" --desktop-pipe' }
  }
}
function taskkill.exe { exit 97 }
function Invoke-RestMethod { exit 98 }
& (Join-Path $PSScriptRoot 'stop-all.ps1') -AppRoot $PSScriptRoot
exit $LASTEXITCODE
`);
  const data = path.join(root, 'data');
  fs.mkdirSync(data);
  const paused = path.join(data, 'PAUSED');
  const lock = pid => fs.writeFileSync(path.join(data, '.data.lock'), JSON.stringify({
    version: 1, host: os.hostname(), pid,
  }));
  lock(987654);
  fs.writeFileSync(path.join(data, 'server-port.txt'), '1');
  const stop = async (running = false) => {
    const env = { ...process.env, FIXTURE_STILL_RUNNING: running ? '1' : '0' };
    delete env.PSModulePath;
    const child = spawn('powershell.exe', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', runner],
      { cwd: root, env, windowsHide: true, timeout: 10000 });
    let output = '';
    for (const stream of [child.stdout, child.stderr]) stream.on('data', chunk => { output += chunk; });
    const [code] = await once(child, 'close');
    return { code, output };
  };
  return { paused, lock, stop };
}

test('stop-all 经本机管道核对数据锁、回执 PID 与退出状态，拒绝时保留暂停状态', windows, async t => {
  const { root, server, requests, key } = await fixture(t);
  const { paused, lock, stop } = stopFixture(root);
  lock(987655);
  assert.equal((await stop()).code, 1);
  assert.equal(requests.length, 0);
  lock(987654);
  server.reply = { ok: true, pid: 987655 };
  const mismatch = await stop();
  assert.equal(mismatch.code, 1);
  assert.equal(mismatch.output.includes(key), false);
  assert.deepEqual(requests, [{ action: 'stop-owned-kernel', payload: { pid: 987654 } }]);
  assert.equal(fs.existsSync(paused), false);
  server.reply = { ok: false, pid: 987654 };
  assert.equal((await stop()).code, 1);
  assert.equal(fs.existsSync(paused), false);
  server.reply = { ok: true, pid: 987654 };
  assert.equal((await stop(true)).code, 1);
  assert.equal(fs.existsSync(paused), false);
  const done = await stop();
  assert.equal(done.code, 0, done.output);
  assert.equal(requests.length, 4);
  assert.equal(fs.existsSync(paused), true);
});

test('stop-all 识别短名父目录下的长名登记，存在两份登记时拒绝停机', windows, async t => {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'whale phone parent-'));
  t.after(() => fs.rmSync(base, { recursive: true, force: true }));
  const alias = spawnSync('powershell.exe', ['-NoProfile', '-Command',
    '[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); ' +
    '(New-Object -ComObject Scripting.FileSystemObject).GetFolder($env:PHONE_PARENT).ShortPath'],
  { env: { ...process.env, PHONE_PARENT: base }, windowsHide: true, encoding: 'utf8' });
  assert.equal(alias.status, 0, alias.stderr);
  const parent = alias.stdout.trim();
  assert.equal(fs.realpathSync.native(parent), fs.realpathSync.native(base));
  const { root, requests } = await fixture(t, parent);
  const full = fs.realpathSync.native(root);
  if (full.toUpperCase() === root.toUpperCase()) return t.skip('此卷未提供短文件名');
  const { stop, paused } = stopFixture(root);
  const fullId = createHash('sha256').update(full.toUpperCase()).digest('hex').toUpperCase();
  const conflict = path.join(root, 'local', 'WhaleGirlRemoteConsole', 'launcher-' + fullId + '.json');
  fs.writeFileSync(conflict, '{}');
  assert.equal((await stop()).code, 1);
  assert.equal(requests.length, 0);
  assert.equal(fs.existsSync(paused), false);
  fs.unlinkSync(conflict);
  const done = await stop();
  assert.equal(done.code, 0, done.output);
  assert.deepEqual(requests, [{ action: 'stop-owned-kernel', payload: { pid: 987654 } }]);
  assert.equal(fs.existsSync(paused), true);
});

test('stop-all 不回退到旧端口，不接受混合登记或非本机管道', windows, async t => {
  const { root, pipe, register, requests } = await fixture(t);
  const { paused, stop } = stopFixture(root);
  const trap = await tcpTrap(t);
  fs.writeFileSync(paused, 'existing');
  for (const invalid of [null, '\\\\remote\\pipe\\' + pipe, pipe.slice(0, -32) + hex(16)]) {
    register({ pipe: invalid, port: trap.port });
    assert.equal((await stop()).code, 1);
    assert.equal(fs.readFileSync(paused, 'utf8'), 'existing');
  }
  assert.equal(trap.hits(), 0);
  assert.equal(requests.length, 0);
});
