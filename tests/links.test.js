'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const http = require('node:http');
const dns = require('node:dns');

const { fetchUrl, describeLink } = require('../src/adapters/links');

test('域名解析到内网/回环要拦下（SSRF），解析失败按网络错误返回', async (t) => {
  t.mock.method(dns, 'lookup', (host, cb) => cb(null, '10.1.2.3'));
  const blocked = await fetchUrl('http://public.example/', { timeoutMs: 500 });
  assert.equal(blocked.ok, false);
  assert.equal(blocked.error, 'private_host');

  dns.lookup.mock.restore();
  t.mock.method(dns, 'lookup', (host, cb) => {
    const err = Object.assign(new Error('not found'), { code: 'ENOTFOUND' });
    cb(err);
  });
  const failed = await fetchUrl('http://no-such-host.example/', { timeoutMs: 500 });
  assert.equal(failed.ok, false);
  assert.equal(failed.error, 'ENOTFOUND', '解析失败不能吞成 private_host');
});

test('allowPrivate 语义不变：显式放行时不做 DNS 拦截', async (t) => {
  const server = http.createServer((req, res) => { res.end('<title>ok</title>'); });
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  t.after(() => new Promise((r) => server.close(r)));
  const port = server.address().port;
  const info = await describeLink(`http://127.0.0.1:${port}/p`, { allowPrivate: true, timeoutMs: 1000 });
  assert.equal(info.ok, true);
  assert.equal(info.title, 'ok');
});

test('重定向链共用一个总预算，不会每跳重新计时', async () => {
  let hits = 0;
  const server = http.createServer((req, res) => {
    hits += 1;
    setTimeout(() => {
      if (req.url === '/0') { res.writeHead(302, { location: '/1' }); res.end(); return; }
      if (req.url === '/1') { res.writeHead(302, { location: '/2' }); res.end(); return; }
      if (req.url === '/2') { res.writeHead(302, { location: '/3' }); res.end(); return; }
      res.writeHead(200, { 'content-type': 'text/html' });
      res.end('<title>done</title>');
    }, 120);
  });
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  const port = server.address().port;
  const started = Date.now();
  // 4 跳 × 120ms = 480ms；总预算 200ms，旧实现每跳重新计时才会全部跑完
  const res = await fetchUrl(`http://127.0.0.1:${port}/0`, { timeoutMs: 200, allowPrivate: true });
  const elapsed = Date.now() - started;
  await new Promise((r) => server.close(r));
  assert.equal(res.ok, false);
  assert.equal(res.error, 'timeout');
  assert.ok(hits < 4, '不该把每一跳都跑满：实际请求了 ' + hits + ' 次');
  assert.ok(elapsed < 600, '总耗时应该接近总预算，实际 ' + elapsed + 'ms');
});
