'use strict';

const http = require('node:http');
const { randomBytes } = require('node:crypto');
const { readFileSync } = require('node:fs');
const path = require('node:path');
const { runtimePaths } = require('./linux-adapter');

const prefix = '/console/desktop/';
const cookieName = 'whaleDesktop';
const ttl = 90000;

function sameSite(req) {
  if (req.headers['sec-fetch-site'] && !['same-origin', 'none'].includes(req.headers['sec-fetch-site'])) return false;
  if (!req.headers.origin) return true;
  try {
    const origin = new URL(req.headers.origin);
    return ['http:', 'https:'].includes(origin.protocol) && origin.host === req.headers.host;
  } catch { return false; }
}

function desktopPassword(env = process.env) {
  if (env.SELKIES_BASIC_AUTH_PASSWORD || env.PASSWORD) return env.SELKIES_BASIC_AUTH_PASSWORD || env.PASSWORD;
  const file = env.SELKIES_BASIC_AUTH_PASSWORD_FILE || path.join(path.dirname(runtimePaths(env).socket), 'selkies.password');
  return readFileSync(file, 'utf8').trim();
}

function createDesktopProxy({ enabled, control, pairingExpiresAt, password = desktopPassword }) {
  let session = null;
  let changing = false;
  let checking = false;
  const expired = () => pairingExpiresAt > 0 && Date.now() >= pairingExpiresAt;
  const cookie = req => (req.headers.cookie || '').split(';').map(item => item.trim())
    .find(item => item.startsWith(cookieName + '='))?.slice(cookieName.length + 1);
  const fail = (status, message) => Object.assign(new Error(message), { status });

  async function runtime(action, payload) {
    const result = await control(action, payload);
    if (!result?.ok) throw fail(409, result?.error || '微信控制状态不可用。');
    return result.data || {};
  }

  function active(req) {
    return enabled && sameSite(req) && !expired() && session && session.expires > Date.now() && cookie(req) === session.id;
  }

  async function end(current) {
    if (!current) return;
    if (session === current) session = null;
    for (const socket of current.sockets) socket.destroy();
    // 旧租约释放失败也不能继续保留画面；Supervisor 会按租期进入恢复检查。
    await runtime('control-release', { owner: current.owner }).catch(() => {});
  }

  function setCookie(req, res, value, age) {
    const secure = req.socket.encrypted || req.headers.origin?.startsWith('https:') || req.headers['x-forwarded-proto'] === 'https';
    res.setHeader('Set-Cookie', `${cookieName}=${value}; Path=${prefix}; HttpOnly; SameSite=Strict; Max-Age=${age}${secure ? '; Secure' : ''}`);
  }

  async function claim(req, res, current) {
    await runtime('control-claim', { owner: current.owner, ttlSeconds: 90 });
    // 等待接管期间浏览器可能已关闭，不能让一个收不到 Cookie 的页面继续占用微信。
    if (res.destroyed || expired()) {
      await end(current);
      throw fail(409, '微信画面请求已失效，请重新打开。');
    }
    current.expires = Date.now() + ttl;
    setCookie(req, res, current.id, 90);
  }

  async function command(req, res, action) {
    if (!enabled) throw fail(404, '轻量版不提供微信画面。');
    if (!sameSite(req) || expired()) throw fail(401, '画面会话已失效，请重新配对。');
    if (changing) throw fail(409, '正在切换微信控制，请稍后重试。');
    changing = true;
    try {
      if (action === 'close') {
        if (session && cookie(req) !== session.id) throw fail(409, '画面由其他页面接管。');
        await end(session);
        setCookie(req, res, '', 0);
        return { closed: true };
      }
      if (action === 'renew') {
        if (!active(req)) throw fail(401, '画面会话已失效，请重新打开。');
        const current = session;
        const lease = await runtime('control-status');
        if (lease.owner !== current.owner) { await end(current); throw fail(409, '微信控制权已释放。'); }
        await claim(req, res, current);
        return { expiresAt: current.expires };
      }
      if (action !== 'open') throw fail(400, '未知画面操作。');
      if (session && session.expires <= Date.now()) await end(session);
      if (session) throw fail(409, '微信画面已在其他页面打开，请先关闭。');
      const host = await runtime('host-state');
      const info = host.runtime;
      if (!info?.browserDesktop) throw fail(404, '当前运行模式不提供微信画面。');
      const port = info.ports?.stream;
      if (!Number.isInteger(port) || port < 1 || port > 65535) throw fail(503, '微信画面端口不可用。');
      const secret = password();
      if (!secret) throw fail(503, '微信画面服务尚未就绪，请稍后重试。');
      const id = randomBytes(24).toString('hex');
      const current = { id, owner: 'desktop-' + id, port, expires: 0, sockets: new Set(),
        authorization: 'Basic ' + Buffer.from(`${process.env.SELKIES_BASIC_AUTH_USER || 'whale'}:${secret}`).toString('base64') };
      await claim(req, res, current);
      session = current;
      return { url: prefix, expiresAt: current.expires };
    } finally { changing = false; }
  }

  function proxyHeaders(req, current) {
    const result = { ...req.headers, host: `127.0.0.1:${current.port}`, authorization: current.authorization };
    for (const key of ['cookie', 'forwarded', 'x-forwarded-host', 'x-forwarded-proto', 'x-forwarded-for']) delete result[key];
    if (result.origin) result.origin = `http://127.0.0.1:${current.port}`;
    return result;
  }

  function track(current, socket) {
    current.sockets.add(socket);
    socket.once('close', () => current.sockets.delete(socket));
  }

  async function allowed(req) {
    if (!active(req)) throw fail(401, '请配对并重新打开微信画面。');
    const current = session;
    const lease = await runtime('control-status');
    if (!active(req) || lease.owner !== current.owner) throw fail(409, '微信控制权已失效。');
    return current;
  }

  async function handle(req, res) {
    if (!['GET', 'HEAD', 'POST', 'PUT', 'DELETE', 'OPTIONS'].includes(req.method)) throw fail(405, '不支持的画面请求。');
    const current = await allowed(req);
    const upstream = http.request({ hostname: '127.0.0.1', port: current.port, path: req.url,
      method: req.method, headers: proxyHeaders(req, current) }, response => {
      // 串流服务的 CSP 只允许同源嵌入；不继承管理页禁止脚本和嵌入的策略。
      const responseHeaders = { ...response.headers, 'cache-control': 'no-store' };
      for (const key of ['set-cookie', 'www-authenticate']) delete responseHeaders[key];
      res.removeHeader('Content-Security-Policy');
      res.writeHead(response.statusCode, responseHeaders);
      response.pipe(res);
    });
    upstream.on('socket', socket => track(current, socket));
    upstream.setTimeout(15000, () => upstream.destroy());
    upstream.on('error', () => {
      if (!res.headersSent) { res.writeHead(502, { 'Content-Type': 'text/plain; charset=utf-8' }); res.end('微信画面服务暂时不可用，请关闭后重试。'); }
      else res.destroy();
    });
    res.on('close', () => upstream.destroy());
    req.pipe(upstream);
  }

  async function upgrade(req, socket, head) {
    socket.on('error', () => {});
    try {
      if (!req.url?.startsWith(prefix) || req.headers.upgrade?.toLowerCase() !== 'websocket' || !req.headers.origin) throw fail(403);
      const current = await allowed(req);
      const upstream = http.request({ hostname: '127.0.0.1', port: current.port, path: req.url,
        headers: proxyHeaders(req, current) });
      track(current, socket);
      upstream.on('socket', connection => track(current, connection));
      upstream.setTimeout(10000, () => upstream.destroy());
      upstream.on('upgrade', (response, connection, upstreamHead) => {
        if (!active(req) || session !== current) { connection.destroy(); socket.destroy(); return; }
        connection.setTimeout(0);
        const lines = [`HTTP/1.1 ${response.statusCode} ${response.statusMessage}`];
        for (const [name, value] of Object.entries(response.headers)) {
          if (!['set-cookie', 'www-authenticate'].includes(name)) lines.push(`${name}: ${value}`);
        }
        socket.write(lines.join('\r\n') + '\r\n\r\n');
        if (upstreamHead.length) socket.write(upstreamHead);
        if (head.length) connection.write(head);
        connection.pipe(socket).pipe(connection);
        socket.on('close', () => connection.destroy());
        connection.on('error', () => socket.destroy());
      });
      upstream.on('response', response => { response.resume(); socket.destroy(); });
      upstream.on('error', () => socket.destroy());
      socket.on('error', () => upstream.destroy());
      socket.on('close', () => upstream.destroy());
      upstream.end();
    } catch { socket.end('HTTP/1.1 403 Forbidden\r\nConnection: close\r\n\r\n'); }
  }

  const timer = setInterval(async () => {
    if (!session || changing || checking) return;
    checking = true;
    const current = session;
    try {
      const lease = await runtime('control-status');
      if (expired() || current.expires <= Date.now() || lease.owner !== current.owner) await end(current);
    } catch { await end(current); }
    finally { checking = false; }
  }, 2000);
  timer.unref();
  return { command, handle, upgrade, dispose() { clearInterval(timer); void end(session); } };
}

module.exports = { createDesktopProxy, sameSite };
