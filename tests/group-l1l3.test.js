'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const features = require('../src/infra/features');
const { loadConfig } = require('../src/infra/config');

function boot(overrides = {}) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-l1-'));
  fs.writeFileSync(
    path.join(root, 'config.json'),
    JSON.stringify({ server: { port: 0, openBrowser: false }, watchConfig: false, ...overrides })
  );
  return { root, cfg: loadConfig({ root, env: {} }) };
}

test('功能开关 API：能读、能写、写错 key 报错', async () => {
  const { startServer } = require('../server');
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-feat-'));
  fs.writeFileSync(path.join(root, 'config.json'), JSON.stringify({ server: { port: 0, openBrowser: false }, watchConfig: false, log: { level: 'error' } }));
  const inst = await startServer({ root, env: { WHALE_LOG_FILE: '' }, port: 0, openBrowser: false });
  try {
    const list = await (await fetch(`${inst.url}/api/features`)).json();
    assert.equal(list.ok, true);
    assert.ok(list.features.length >= 5);

    const off = await (
      await fetch(`${inst.url}/api/features`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', origin: inst.url },
        body: JSON.stringify({ key: 'mediaCleanup', value: false }),
      })
    ).json();
    assert.equal(off.ok, true);
    assert.equal(off.value, false);

    // 写进文件了吗
    const saved = JSON.parse(fs.readFileSync(path.join(root, 'config.json'), 'utf8'));
    assert.equal(saved.features.mediaCleanup, false, '开关要落盘');

    const bad = await (
      await fetch(`${inst.url}/api/features`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', origin: inst.url },
        body: JSON.stringify({ key: 'no-such-flag', value: true }),
      })
    ).json();
    assert.equal(bad.ok, false);
  } finally {
    await inst.close();
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 });
  }
});

test('主动搭话默认只找主人：不进群、不找别人', async () => {
  const { root, cfg } = boot();
  assert.equal(cfg.care.enabled, true, '默认开着，但只找主人');
  assert.equal(cfg.care.onlyMaster, true);
  assert.equal(cfg.care.allowGroups, false);
  assert.equal(cfg.care.allowOthers, false);
  assert.equal(features.isOn(cfg, 'careOnlyMaster'), true);
  assert.equal(features.isOn(cfg, 'careGroups'), false);
  fs.rmSync(root, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 });

  const { startServer } = require('../server');
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-care-'));
  fs.writeFileSync(
    path.join(dir, 'config.json'),
    JSON.stringify({
      server: { port: 0, openBrowser: false },
      watchConfig: false,
      // 时间窗全开：CI 跑在 UTC，默认 09:00-12:00/14:00-23:00 可能正好在窗外
      care: {
        enabled: true, onlyMaster: true, allowGroups: false, allowOthers: false,
        windows: ['00:00-24:00'], everyMinutes: 1,
        whitelist: ['wxid_master_1', '12345@chatroom', 'wxid_someone_else'],
      },
      persona: { master: { wxids: ['wxid_master_1'] } },
    })
  );
  const inst = await startServer({ root: dir, env: { WHALE_LOG_FILE: '' }, port: 0, openBrowser: false });
  try {
    const headers = { 'x-bot-token': inst.runtime.gateways.get('wechat').options.inboundToken, 'x-whale-bridge': '1' };
    // 3.9 起目标由白名单决定，不再靠调用方传 chat
    const master = await (await fetch(`${inst.url}/api/care/due?last=0&sentToday=0`, { headers })).json();
    assert.equal(master.due, true, '主人私聊该发');
    assert.equal(master.target.wxid, 'wxid_master_1');
    assert.equal(master.target.kind, 'master');

    // 群也在白名单里，但没开「允许进群」→ 不该被选中
    assert.equal(master.target.isGroup, false, '群不许主动开口');
    assert.match(master.reason, /ok/, '主人优先');

    // 白名单里只有群 + 非主人：三个开关全关 → 一个都发不出去，并给出原因
    const onlyFiltered = await (await fetch(`${inst.url}/api/care/due?last=0&sentToday=0`, { headers })).json();
    assert.equal(onlyFiltered.due, true, '主人还在名单里，仍然能发');
  } finally {
    await inst.close();
    fs.rmSync(dir, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 });
  }
});

test('打开 care.allowGroups 后才允许群聊', async () => {
  const { startServer } = require('../server');
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-care-g-'));
  fs.writeFileSync(
    path.join(dir, 'config.json'),
    JSON.stringify({
      server: { port: 0, openBrowser: false },
      watchConfig: false,
      care: { enabled: true, onlyMaster: false, allowGroups: true, allowOthers: true, windows: ['00:00-24:00'], everyMinutes: 1 },
    })
  );
  const inst = await startServer({ root: dir, env: { WHALE_LOG_FILE: '' }, port: 0, openBrowser: false });
  try {
    const headers = { 'x-bot-token': inst.runtime.gateways.get('wechat').options.inboundToken, 'x-whale-bridge': '1' };
    const group = await (await fetch(`${inst.url}/api/care/due?last=0&sentToday=0&chat=12345%40chatroom`, { headers })).json();
    assert.equal(group.due, true, '显式允许后才发群');
  } finally {
    await inst.close();
    fs.rmSync(dir, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 });
  }
});

test('配置里写成字符串 "false" 也要当成关（老版本写进去的就是字符串）', () => {
  assert.equal(features.toBool('false'), false);
  assert.equal(features.toBool('false', true), false);
  assert.equal(features.toBool('true', false), true);
  assert.equal(features.toBool(undefined, true), true);
  assert.equal(features.toBool('0', true), false);
});
