'use strict';

// Real production functions; only the transport is replaced. No WeChat, real LLM, or network.
const test = require('node:test');
const assert = require('node:assert/strict');
const https = require('node:https');
const { EventEmitter } = require('node:events');
const web = require('../src/adapters/websearch');

function hostname(call) {
  return new URL(call.url).hostname;
}

function fakeHttps(t, handler) {
  const calls = [];
  const timers = new Set();
  const later = (fn, ms = 0) => {
    const timer = setTimeout(() => { timers.delete(timer); fn(); }, ms);
    timers.add(timer);
    return timer;
  };
  t.after(() => { for (const timer of timers) clearTimeout(timer); });
  t.mock.method(https, 'get', (url, options, callback) => {
    const call = { url: String(url), options, destroyed: false };
    calls.push(call);
    const callIndex = calls.length - 1;
    const req = new EventEmitter();
    let res;
    let idleTimer;
    let idleMs;
    let idleCallback;
    const resetIdle = () => {
      clearTimeout(idleTimer);
      if (idleMs) idleTimer = later(idleCallback, idleMs);
    };
    req.setTimeout = (ms, cb) => { idleMs = ms; idleCallback = cb; resetIdle(); return req; };
    req.destroy = (err) => {
      call.destroyed = true;
      clearTimeout(idleTimer);
      if (res) res.destroy();
      if (err) queueMicrotask(() => req.emit('error', err));
    };
    later(() => {
      if (call.destroyed) return;
      const spec = handler(call, callIndex) || {};
      if (spec.error) return req.emit('error', new Error(spec.error));
      if (spec.never) return;
      res = new EventEmitter();
      res.statusCode = spec.status || 200;
      res.headers = spec.headers || {};
      res.complete = false;
      res.destroyed = false;
      res.resume = () => res;
      res.destroy = () => { res.destroyed = true; res.emit('close'); };
      callback(res);
      if (spec.aborted) return later(() => res.emit('aborted'));
      if (spec.streamError) return later(() => res.emit('error', new Error('stream error')));
      if (spec.drip) {
        const drip = () => {
          if (res.destroyed) return;
          res.emit('data', Buffer.from(' '));
          resetIdle();
          later(drip, 5);
        };
        return drip();
      }
      later(() => {
        if (res.destroyed) return;
        res.emit('data', Buffer.from(spec.body || ''));
        res.complete = true;
        clearTimeout(idleTimer);
        res.emit('end');
        res.emit('close');
      }, spec.delay || 0);
    });
    return req;
  });
  return calls;
}

const bing = (...rows) => rows.map(([title, url, snippet = title]) =>
  `<li class="b_algo"><h2><a href="${url}">${title}</a></h2><p>${snippet}</p></li>`).join('');

test('search trace reports source/filter evidence without query or body and cannot break results', async (t) => {
  fakeHttps(t, () => ({ body: bing(['显卡行情 A', 'https://example.test/a'], ['显卡行情 B', 'https://example.test/b']) }));
  const events = [];
  const results = await web.search('显卡行情', { trace: (stage, data) => events.push({ stage, ...data }) });
  assert.ok(results.length > 0);
  assert.ok(events.some(e => e.stage === 'filter' && e.parsed === 2));
  assert.ok(events.some(e => e.stage === 'result' && e.sources.includes('example.test')));
  assert.ok(!JSON.stringify(events).includes('显卡行情'));
  const again = await web.search('显卡行情', { trace: () => { throw new Error('broken logger'); } });
  assert.deepEqual(again, results);
});


test('drip-fed response has an absolute deadline and destroys the request', async (t) => {
  const calls = fakeHttps(t, () => ({ drip: true }));
  const started = Date.now();
  assert.deepEqual(await web.search('显卡行情', { timeoutMs: 35 }), []);
  assert.ok(Date.now() - started < 500);
  assert.ok(calls.length >= 2, 'both first-round sources start');
  assert.ok(calls.every(call => call.destroyed), 'all requests close within the shared deadline');
});

test('redirect cycles are bounded and preserve required Weibo headers', async (t) => {
  const calls = fakeHttps(t, () => ({ status: 302, headers: { location: '/ajax/side/hotSearch' } }));
  // This case checks the redirect count. The next case checks the short deadline.
  // Leave enough wall-clock budget when the full suite runs concurrently in CI.
  assert.equal(await web.weiboHotText(10, 2000), '');
  assert.equal(calls.length, 6);
  for (const call of calls) assert.equal(call.options.headers.Referer, 'https://weibo.com/');
});

test('redirects share one wall-clock budget', async (t) => {
  const calls = fakeHttps(t, () => ({ status: 302, headers: { location: '/again' } }));
  assert.equal(await web.weiboHotText(10, 5), '');
  assert.ok(calls.length <= 6);
});

const so = (title, url, snippet = title) => `<li class="res-list" data-result-type="normal"><h3 class="res-title"><a href="https://www.so.com/link?m=fixture" data-mdurl="${url}">${title}</a></h3><p class="res-desc">${snippet}</p></li>`;

test('360 解析真实地址、摘要和实体，丢弃广告、不透明跳转和危险链接', () => {
  const { parseSo360 } = require('../src/adapters/search/so360');
  const html = so('<em>显卡</em>报价', 'https://example.test/price?id=1&amp;utm_source=so', '5天前&nbsp;-&nbsp;显卡价格')
    + '<li class="res-list"><h3 class="res-title"><a href="https://www.so.com/link?m=opaque">不透明</a></h3></li>'
    + '<li class="res-list"><h3 class="res-title"><a href="javascript:alert(1)">危险</a></h3></li>'
    + '<li class="advert"><h3 class="res-title"><a href="https://ad.test/">广告</a></h3></li>';
  assert.deepEqual(parseSo360(html), [{ title: '显卡报价', url: 'https://example.test/price?id=1', snippet: '5天前 - 显卡价格' }]);
});

test('实际返回域名也必须符合平台约束，备用源不能绕过', async t => {
  const calls = fakeHttps(t, call => hostname(call) === 'www.so.com'
    ? { body: so('三体动画', 'https://www.bilibili.com/video/test') }
    : { body: bing(['三体动画', 'https://other.test/video']) });
  const value = await web.searchResult('三体动画 site:bilibili.com', { timeoutMs: 1000 });
  assert.deepEqual(value.items.map(x => new URL(x.url).hostname), ['www.bilibili.com']);
  for (const call of calls) assert.match(new URL(call.url).searchParams.get('q'), /site:bilibili\.com/);
});

test('解析结构变化与空结果有不同状态，错误不泄露页面内容', async t => {
  const events = [];
  fakeHttps(t, () => ({ body: '<html>private-page-body changed markup</html>' }));
  const value = await web.searchResult('显卡行情', { timeoutMs: 1000, trace: (stage, data) => events.push({ stage, ...data }) });
  assert.equal(value.status, 'failed');
  assert.equal(value.reason, 'parse_error');
  assert.doesNotMatch(JSON.stringify(events), /private-page-body|显卡行情/);
});

test('360 同址跳转携带刚设置的会话 Cookie，避免重复 302', async t => {
  const { getText } = require('../src/adapters/search/transport');
  const calls = fakeHttps(t, call => call.options.headers.Cookie === 'session=ready'
    ? {body: 'search results'}
    : {status:302, headers:{location:call.url,'set-cookie':['session=ready; Path=/; Secure; HttpOnly']}});
  assert.equal(await getText('https://www.so.com/s?q=test',{timeoutMs:1000}), 'search results');
  assert.equal(calls.length,2);
  assert.equal(calls[0].options.headers.Cookie,undefined);
  assert.equal(calls[1].options.headers.Cookie,'session=ready');
});
test('跳转会话 Cookie 不发给其他站点，也不跨请求持久化', async t => {
  const { getText } = require('../src/adapters/search/transport');
  const calls=fakeHttps(t, (call,index)=> index===0
    ? {status:302,headers:{location:'https://other.example/result','set-cookie':['session=private; Path=/']}}
    : {body:'ok'});
  await getText('https://www.so.com/s?q=test',{timeoutMs:1000});
  await getText('https://www.so.com/s?q=other',{timeoutMs:1000});
  assert.equal(calls.length,3);
  assert.ok(calls.every(call => !call.options.headers.Cookie));
});
