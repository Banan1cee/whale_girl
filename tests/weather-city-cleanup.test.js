'use strict';

/**
 * 天气查询的城市名清洗回归：
 * 路由/关键词常把需求词和地名一起塞进 city（「成都 天气」「成都天气预报」「成都 今天 气温」），
 * 整串丢给 open-meteo geocoding 查不到 → weatherResult 返回空 → 退化成 Bing 泛搜，答出一堆别的城市。
 */
const test = require('node:test');
const assert = require('node:assert/strict');

test('城市名裹着「天气/今天」等需求词时先清洗再地理编码（「拉萨 天气」→「拉萨」）', async (t) => {
  const { tidyCity, geocodeCity } = require('../src/adapters/search/weather');
  assert.equal(tidyCity('拉萨 天气'), '拉萨');
  assert.equal(tidyCity('拉萨天气预报'), '拉萨');
  assert.equal(tidyCity('拉萨 今天 气温'), '拉萨');
  assert.equal(tidyCity(' 哈尔滨，明天 冷不冷？'), '哈尔滨');
  assert.equal(tidyCity('   '), '');

  const { EventEmitter } = require('node:events');
  const https = require('node:https');
  const urls = [];
  t.mock.method(https, 'get', (url, opts, callback) => {
    urls.push(decodeURIComponent(String(url)));
    const req = new EventEmitter();
    req.destroy = () => {};
    queueMicrotask(() => {
      const res = new EventEmitter();
      Object.assign(res, { statusCode: 200, headers: {}, complete: true });
      callback(res);
      res.emit('data', Buffer.from(JSON.stringify({ results: [
        { name: '拉萨', admin1: '西藏', latitude: 29.65, longitude: 91.1, timezone: 'Asia/Shanghai' },
      ] })));
      res.emit('end');
    });
    return req;
  });
  const place = await geocodeCity('拉萨 天气');
  assert.equal(place?.name, '拉萨', '地理编码应按清洗后的地名查到结果');
  assert.equal(urls.length, 1);
  assert.match(urls[0], /name=拉萨&/, '请求 geocoding 时不能把「天气」一起塞进 name');
  assert.equal(await geocodeCity('今天 天气怎么样？'), null);
  assert.equal(urls.length, 1, '只剩需求词时不发出地理编码请求');
});

test('清洗需求后缀保留地名自带的标点，避免合并不同的地理编码缓存键', () => {
  const { tidyCity } = require('../src/adapters/search/weather');
  assert.equal(tidyCity('St. Louis'), 'St. Louis');
  assert.equal(tidyCity('Washington, D.C. 天气'), 'Washington, D.C.');
  assert.equal(tidyCity('成都，明天上午天气怎么样？'), '成都');
});
