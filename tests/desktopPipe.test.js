'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');
const { execFileSync, spawn } = require('node:child_process');
const { once } = require('node:events');

const ROOT = path.resolve(__dirname, '..');
const SERVER = path.join(ROOT, 'server.js');
const WINDOWS = process.platform === 'win32';
const DEFAULT_BRIDGE_TOKEN = 'change-me-wechat';
const STALE_PORT = '43123';

function delay(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms).unref());
}

function desktopPipePath() {
  return '\\\\.\\pipe\\whale-' + crypto.randomBytes(16).toString('hex');
}

function desktopKey() {
  return crypto.randomBytes(32).toString('hex');
}

function portFile(fixture) {
  return path.join(fixture.dataDir, 'server-port.txt');
}

function redact(value, secrets) {
  let text = String(value || '');
  for (const secret of secrets) {
    if (secret) text = text.split(secret).join('<redacted>');
  }
  return text;
}

function secretTexts(secret) {
  if (!secret) return [];
  const forms = [secret, JSON.stringify(secret).slice(1, -1)];
  if (secret.includes('\\')) forms.push(secret.replaceAll('\\', '/'));
  return [...new Set(forms)];
}

function writeConfig(fixture) {
  const config = {
    server: { port: 0, openBrowser: false, allowRemote: false },
    deepseek: { mock: true },
    env: { autoDetect: false },
    features: { memorySnapshot: false, mediaCleanup: false, envContext: false },
    gateway: {
      wechat: {
        enabled: true,
        inboundToken: DEFAULT_BRIDGE_TOKEN,
        outboundUrl: '',
      },
    },
    diary: { enabled: false },
    log: { level: 'info', trace: false, traceRaw: false },
  };
  fs.mkdirSync(fixture.configDir, { recursive: true });
  fs.writeFileSync(path.join(fixture.configDir, 'config.json'), JSON.stringify(config, null, 2));
}

function createFixture(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-desktop-pipe-'));
  const fixture = {
    dir,
    dataDir: path.join(dir, 'data'),
    configDir: path.join(dir, 'config'),
    children: [],
  };
  fs.mkdirSync(fixture.dataDir, { recursive: true });
  writeConfig(fixture);

  t.after(async () => {
    for (const child of fixture.children) {
      if (child.exitCode === null && child.signalCode === null) {
        const exited = once(child, 'exit');
        try { child.stdin?.end(); } catch { /* already closed */ }
        const done = await Promise.race([
          exited.then(() => true),
          delay(3000).then(() => false),
        ]);
        if (!done && child.exitCode === null && child.signalCode === null) {
          child.kill();
          await Promise.race([once(child, 'exit'), delay(3000)]);
        }
      }
    }
    for (let attempt = 0; attempt < 10; attempt += 1) {
      try {
        fs.rmSync(dir, { recursive: true, force: true, maxRetries: 6, retryDelay: 100 });
        break;
      } catch (error) {
        if (attempt === 9) throw error;
        await delay(100);
      }
    }
  });
  return fixture;
}

function baseEnv(fixture, extra = {}) {
  const env = { ...process.env };
  for (const name of [
    'WHALE_DESKTOP_PIPE',
    'WHALE_DESKTOP_KEY',
    'WHALE_DESKTOP_PID',
    'WHALE_DATA_HOME',
    'WHALE_CONFIG_HOME',
    'PORT',
    'HOST',
  ]) {
    delete env[name];
  }
  return {
    ...env,
    WHALE_DATA_HOME: fixture.dataDir,
    WHALE_CONFIG_HOME: fixture.configDir,
    WHALE_CONTROL_STDIN: '1',
    WHALE_LOG_FILE: '',
    ...extra,
  };
}

function spawnKernel(fixture, args, env) {
  const child = spawn(process.execPath, [SERVER, ...args], {
    cwd: ROOT,
    env,
    windowsHide: true,
    stdio: ['pipe', 'pipe', 'pipe'],
  });
  const output = { text: '' };
  child.stdout.setEncoding('utf8');
  child.stderr.setEncoding('utf8');
  child.stdout.on('data', (chunk) => { output.text += chunk; });
  child.stderr.on('data', (chunk) => { output.text += chunk; });
  fixture.children.push(child);
  return { child, output };
}

function requestOnce(connect, urlPath, options = {}) {
  // One connection and one write per call; do not replay a request after bytes are sent.
  return new Promise((resolve, reject) => {
    const method = options.method || 'GET';
    const headers = {};
    for (const [name, value] of Object.entries(options.headers || {})) {
      headers[name.toLowerCase()] = value;
    }
    if (headers.host === undefined) {
      headers.host = connect.socketPath ? 'localhost' : `127.0.0.1:${connect.port}`;
    }
    if (headers.connection === undefined) headers.connection = 'close';

    let body;
    if (options.rawBody !== undefined) {
      body = Buffer.isBuffer(options.rawBody)
        ? options.rawBody
        : Buffer.from(String(options.rawBody));
    } else if (options.body !== undefined) {
      body = Buffer.from(JSON.stringify(options.body));
      if (headers['content-type'] === undefined) headers['content-type'] = 'application/json';
    }
    if (body !== undefined) headers['content-length'] = body.length;

    const req = http.request({
      ...connect,
      path: urlPath,
      method,
      headers,
      agent: false,
    }, (res) => {
      const chunks = [];
      res.on('error', reject);
      res.on('aborted', () => {
        reject(Object.assign(new Error('response aborted'), { code: 'ECONNRESET' }));
      });
      res.on('data', (chunk) => chunks.push(chunk));
      res.on('end', () => {
        const raw = Buffer.concat(chunks).toString('utf8');
        let json = null;
        try { json = JSON.parse(raw); } catch { /* non-JSON response */ }
        resolve({ status: res.statusCode, headers: res.headers, json, raw });
      });
    });
    req.setTimeout(options.timeout ?? 5000, () => {
      req.destroy(Object.assign(new Error('request timed out'), { code: 'ETIMEDOUT' }));
    });
    req.on('error', reject);
    req.end(body);
  });
}

function pipeRequest(pipe, urlPath, options = {}) {
  return requestOnce({ socketPath: pipe }, urlPath, options);
}

function httpRequest(port, urlPath, options = {}) {
  return requestOnce({ host: '127.0.0.1', port }, urlPath, options);
}

async function waitForPipe(handle, pipe, key, secrets, timeout = 15000) {
  const deadline = Date.now() + timeout;
  let lastError = null;
  while (Date.now() < deadline) {
    if (handle.child.exitCode !== null || handle.child.signalCode !== null) {
      throw new Error('kernel exited before pipe became ready\n' + redact(handle.output.text, secrets));
    }
    try {
      const response = await pipeRequest(pipe, '/healthz', {
        headers: { 'x-whale-desktop-key': key },
        timeout: 1500,
      });
      if (response.status === 200) return response;
      lastError = new Error(`unexpected HTTP ${response.status}`);
    } catch (error) {
      lastError = error;
    }
    await delay(50);
  }
  throw new Error(
    `desktop pipe did not become ready: ${lastError ? lastError.message : 'timeout'}\n`
      + redact(handle.output.text, secrets)
  );
}

async function waitForTcpPort(fixture, handle, secrets, timeout = 15000) {
  const file = portFile(fixture);
  const deadline = Date.now() + timeout;
  while (Date.now() < deadline) {
    if (handle.child.exitCode !== null || handle.child.signalCode !== null) {
      throw new Error('kernel exited before TCP port was published\n'
        + redact(handle.output.text, secrets));
    }
    try {
      const raw = fs.readFileSync(file, 'utf8').trim();
      if (/^\d+$/.test(raw)) {
        const port = Number(raw);
        if (port > 0 && port <= 65535) return port;
      }
    } catch { /* not written yet */ }
    await delay(50);
  }
  throw new Error('TCP port file was not published\n' + redact(handle.output.text, secrets));
}

async function startPipe(fixture, options = {}) {
  const pipe = desktopPipePath();
  const key = desktopKey();
  assert.match(pipe, /^\\\\\.\\pipe\\whale-[0-9a-f]{32}$/);
  assert.match(key, /^[0-9a-f]{64}$/);
  if (options.stalePort !== false) {
    fs.writeFileSync(portFile(fixture), String(options.stalePort || STALE_PORT), 'utf8');
  }
  const handle = spawnKernel(fixture, ['--desktop-pipe'], baseEnv(fixture, {
    WHALE_DESKTOP_PIPE: pipe,
    WHALE_DESKTOP_KEY: key,
  }));
  const secrets = [pipe, key];
  assert.equal(
    handle.child.spawnargs.some((arg) => arg.includes(pipe) || arg.includes(key)),
    false,
    'desktop credentials must not be passed on the command line'
  );
  const health = await waitForPipe(handle, pipe, key, secrets);
  return { ...handle, pipe, key, secrets, health };
}

async function stopWithEof(handle, secrets) {
  const { child, output } = handle;
  if (child.exitCode !== null || child.signalCode !== null) {
    throw new Error('kernel exited before EOF test');
  }
  const exited = once(child, 'exit');
  child.stdin.end();
  const result = await Promise.race([
    exited.then(([code, signal]) => ({ done: true, code, signal })),
    delay(10000).then(() => ({ done: false })),
  ]);
  if (!result.done) {
    child.kill();
    await Promise.race([once(child, 'exit'), delay(3000)]);
    throw new Error('kernel did not exit after stdin EOF\n' + redact(output.text, secrets));
  }
  assert.equal(result.code, 0, 'kernel should exit cleanly after stdin EOF\n'
    + redact(output.text, secrets));
  assert.equal(result.signal, null);
}

function tcpListenerCount(pid) {
  const script = `$items = @(Get-NetTCPConnection -State Listen -OwningProcess ${Number(pid)} `
    + '-ErrorAction SilentlyContinue); $items.Count';
  try {
    const out = execFileSync('powershell.exe', [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      script,
    ], { encoding: 'utf8', windowsHide: true, timeout: 8000 });
    const count = Number(String(out).trim());
    if (Number.isInteger(count) && count >= 0) return count;
  } catch { /* fall back to netstat if the NetTCPIP module is unavailable */ }

  const out = execFileSync('netstat.exe', ['-ano', '-p', 'TCP'], {
    encoding: 'utf8',
    windowsHide: true,
    timeout: 8000,
  });
  return out.split(/\r?\n/).filter((line) => {
    const parts = line.trim().split(/\s+/);
    return parts.length >= 5
      && parts[0] === 'TCP'
      && /LISTENING/i.test(parts[3])
      && Number(parts[4]) === Number(pid);
  }).length;
}

function assertNoSecretsInOutput(handle, secrets) {
  for (const secret of secrets) {
    for (const form of secretTexts(secret)) {
      assert.equal(
        handle.output.text.includes(form),
        false,
        'desktop secret must not appear in kernel logs or console output'
      );
    }
  }
}

function listFiles(dir) {
  if (!fs.existsSync(dir)) return [];
  const files = [];
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) files.push(...listFiles(full));
    else if (entry.isFile()) files.push(full);
  }
  return files;
}

function assertNoSecretsInFiles(fixture, secrets) {
  const needles = [];
  for (const secret of secrets) {
    for (const form of secretTexts(secret)) needles.push(Buffer.from(form, 'utf8'));
  }
  for (const file of listFiles(fixture.dir)) {
    const data = fs.readFileSync(file);
    for (const needle of needles) {
      assert.equal(
        data.includes(needle),
        false,
        'desktop secret must not be written to temp files: ' + path.relative(fixture.dir, file)
      );
    }
  }
}

test('Windows desktop pipe: no TCP, stale port cleanup, key and CSRF checks', {
  skip: !WINDOWS,
  timeout: 60000,
}, async (t) => {
  const fixture = createFixture(t);
  const occupied = require('node:net').createServer();
  occupied.listen(0, '127.0.0.1');
  await once(occupied, 'listening');
  t.after(() => new Promise((resolve, reject) => {
    occupied.close(error => error ? reject(error) : resolve());
  }));
  const configPath = path.join(fixture.configDir, 'config.json');
  const config = JSON.parse(fs.readFileSync(configPath, 'utf8'));
  config.server.port = occupied.address().port;
  fs.writeFileSync(configPath, JSON.stringify(config));
  const server = await startPipe(fixture);

  assert.equal(server.health.status, 200);
  assert.equal(server.health.json?.pid, server.child.pid);
  assert.equal(fs.existsSync(portFile(fixture)), false,
    'stale server-port.txt must be removed before serving the pipe');
  assert.equal(tcpListenerCount(server.child.pid), 0,
    'desktop pipe kernel must not open a TCP listener');
  assertNoSecretsInOutput(server, server.secrets);

  // libuv 会在连接后继续创建管道实例。检查后续实例仍仅授权当前用户。
  execFileSync('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', `
    $ErrorActionPreference = 'Stop'
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().User
    1..4 | ForEach-Object {
      $client = [IO.Pipes.NamedPipeClientStream]::new('.', $env:TEST_PIPE_NAME)
      try {
        $client.Connect(4000)
        $rules = $client.GetAccessControl().GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])
        if ($rules.Count -ne 2 -or $rules[0].AccessControlType -ne 'Deny' -or
            $rules[0].IdentityReference.Value -ne 'S-1-5-2' -or $rules[1].AccessControlType -ne 'Allow' -or
            $rules[1].IdentityReference -ne $user) { throw 'unexpected named pipe permissions' }
      } finally { $client.Dispose() }
    }
  `], { windowsHide: true, timeout: 20000,
    env: { ...process.env, TEST_PIPE_NAME: path.win32.basename(server.pipe) } });

  const root = await pipeRequest(server.pipe, '/', {
    headers: { 'x-whale-desktop-key': server.key },
  });
  assert.equal(root.status, 404);
  const noKey = await pipeRequest(server.pipe, '/healthz');
  assert.equal(noKey.status, 403);

  const wrongKey = '0'.repeat(64);
  const badKey = await pipeRequest(server.pipe, '/healthz', {
    headers: { 'x-whale-desktop-key': wrongKey },
  });
  assert.equal(badKey.status, 403);
  assert.equal(badKey.raw.includes(wrongKey), false, 'rejected key must not be echoed');

  const upperKey = await pipeRequest(server.pipe, '/healthz', {
    headers: { 'x-whale-desktop-key': server.key.toUpperCase() },
  });
  assert.equal(upperKey.status, 403);

  const goodKey = await pipeRequest(server.pipe, '/healthz', {
    headers: { 'x-whale-desktop-key': server.key },
  });
  assert.equal(goodKey.status, 200);

  const missingToken = await pipeRequest(server.pipe, '/api/bridge/heartbeat', {
    method: 'POST',
    body: { platform: 'wechat', uia: true },
    headers: { 'x-whale-desktop-key': server.key },
  });
  assert.equal(missingToken.status, 403, 'desktop key must not replace gateway token');

  const wrongToken = await pipeRequest(server.pipe, '/api/bridge/heartbeat', {
    method: 'POST',
    body: { platform: 'wechat', uia: true },
    headers: {
      'x-whale-desktop-key': server.key,
      'x-bot-token': 'not-the-gateway-token',
    },
  });
  assert.equal(wrongToken.status, 403);

  const crossOrigin = await pipeRequest(server.pipe, '/api/bridge/heartbeat', {
    method: 'POST',
    body: { platform: 'wechat', uia: true },
    headers: {
      'x-whale-desktop-key': server.key,
      'x-bot-token': DEFAULT_BRIDGE_TOKEN,
      origin: 'http://evil.example',
    },
  });
  assert.equal(crossOrigin.status, 403, 'cross-origin writes must stay blocked');

  const offline = await pipeRequest(server.pipe, '/api/status', {
    headers: { 'x-whale-desktop-key': server.key },
  });
  assert.equal(offline.status, 200);
  assert.equal(
    offline.json.gateways.find((gateway) => gateway.platform === 'wechat').bridge.online,
    false,
    'rejected heartbeat must not mutate bridge state'
  );

  const defaultHeartbeat = await pipeRequest(server.pipe, '/api/bridge/heartbeat', {
    method: 'POST',
    body: { platform: 'wechat', uia: true, ffmpeg: false },
    headers: {
      'x-whale-desktop-key': server.key,
      'x-bot-token': DEFAULT_BRIDGE_TOKEN,
      'x-whale-bridge': '1',
    },
  });
  assert.equal(defaultHeartbeat.status, 200);
  assert.equal(defaultHeartbeat.json?.ok, true);

  const online = await pipeRequest(server.pipe, '/api/status', {
    headers: { 'x-whale-desktop-key': server.key },
  });
  const wechat = online.json.gateways.find((gateway) => gateway.platform === 'wechat');
  assert.equal(wechat.bridge.online, true);
  assert.equal(wechat.bridge.uia, true);
  assert.equal(wechat.bridge.ffmpeg, false);

  const sameOrigin = await pipeRequest(server.pipe, '/api/bridge/heartbeat', {
    method: 'POST',
    body: { platform: 'wechat', uia: false },
    headers: {
      'x-whale-desktop-key': server.key,
      'x-bot-token': DEFAULT_BRIDGE_TOKEN,
      origin: 'http://localhost',
    },
  });
  assert.equal(sameOrigin.status, 200, 'same-origin JSON write with Host localhost must work');

  const nonJson = await pipeRequest(server.pipe, '/api/bridge/heartbeat', {
    method: 'POST',
    rawBody: '{}',
    headers: {
      'x-whale-desktop-key': server.key,
      'x-bot-token': DEFAULT_BRIDGE_TOKEN,
      'content-type': 'text/plain',
      origin: 'http://localhost',
    },
  });
  assert.equal(nonJson.status, 415, 'same-origin API writes must remain JSON-only');

  assertNoSecretsInOutput(server, server.secrets);
  await stopWithEof(server, server.secrets);
  assert.equal(fs.existsSync(portFile(fixture)), false);
  assertNoSecretsInOutput(server, server.secrets);
  assertNoSecretsInFiles(fixture, server.secrets);
});

test('Windows desktop pipe: stdin EOF exits cleanly and restart rejects the old key', {
  skip: !WINDOWS,
  timeout: 60000,
}, async (t) => {
  const fixture = createFixture(t);
  const first = await startPipe(fixture);
  const firstKey = first.key;
  const firstPipe = first.pipe;

  assert.equal(first.health.status, 200);
  assert.equal(first.health.json?.pid, first.child.pid);
  assert.equal(tcpListenerCount(first.child.pid), 0);
  assert.equal(fs.existsSync(portFile(fixture)), false);

  await stopWithEof(first, first.secrets);
  await assert.rejects(
    pipeRequest(firstPipe, '/healthz', {
      headers: { 'x-whale-desktop-key': firstKey },
      timeout: 2000,
    }),
    'old pipe must disappear after the kernel exits'
  );
  assertNoSecretsInOutput(first, first.secrets);

  const second = await startPipe(fixture);
  assert.notEqual(second.pipe, firstPipe);
  assert.notEqual(second.key, firstKey);
  assert.equal(second.health.json?.pid, second.child.pid);
  assert.equal(tcpListenerCount(second.child.pid), 0);
  assert.equal(fs.existsSync(portFile(fixture)), false);

  const oldKey = await pipeRequest(second.pipe, '/healthz', {
    headers: { 'x-whale-desktop-key': firstKey },
  });
  assert.equal(oldKey.status, 403, 'old key must be rejected after restart');

  const newKey = await pipeRequest(second.pipe, '/healthz', {
    headers: { 'x-whale-desktop-key': second.key },
  });
  assert.equal(newKey.status, 200);

  const heartbeat = await pipeRequest(second.pipe, '/api/bridge/heartbeat', {
    method: 'POST',
    body: { platform: 'wechat', uia: true },
    headers: {
      'x-whale-desktop-key': second.key,
      'x-bot-token': DEFAULT_BRIDGE_TOKEN,
    },
  });
  assert.equal(heartbeat.status, 200);

  await stopWithEof(second, second.secrets);
  assertNoSecretsInOutput(first, first.secrets);
  assertNoSecretsInOutput(second, second.secrets);
  assertNoSecretsInFiles(fixture, [...first.secrets, ...second.secrets]);
});

test('Windows kernel explicit --http keeps TCP transport compatible', {
  skip: !WINDOWS,
  timeout: 45000,
}, async (t) => {
  const fixture = createFixture(t);
  const unusedPipe = desktopPipePath();
  const unusedKey = desktopKey();
  const secrets = [unusedPipe, unusedKey];
  const handle = spawnKernel(fixture, ['--http', '--port=0'], baseEnv(fixture, {
    WHALE_DESKTOP_PIPE: unusedPipe,
    WHALE_DESKTOP_KEY: unusedKey,
  }));

  const port = await waitForTcpPort(fixture, handle, secrets);
  assert.equal(fs.readFileSync(portFile(fixture), 'utf8'), String(port));
  await assert.rejects(
    pipeRequest(unusedPipe, '/healthz', {
      headers: { 'x-whale-desktop-key': unusedKey },
      timeout: 1500,
    }),
    'explicit HTTP mode must not create the unused desktop pipe'
  );

  const health = await httpRequest(port, '/healthz');
  assert.equal(health.status, 200);
  assert.equal(health.json?.pid, handle.child.pid);

  const heartbeat = await httpRequest(port, '/api/bridge/heartbeat', {
    method: 'POST',
    body: { platform: 'wechat', uia: true },
    headers: { 'x-bot-token': DEFAULT_BRIDGE_TOKEN },
  });
  assert.equal(heartbeat.status, 200);

  await stopWithEof(handle, secrets);
  assert.equal(fs.existsSync(portFile(fixture)), false);
  assertNoSecretsInOutput(handle, secrets);
  assertNoSecretsInFiles(fixture, secrets);
});
