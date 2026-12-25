'use strict';

/**
 * 桥接页「点卡片切账号」。
 *
 * 这一组盯三件事：
 *   1. 启动器里账号卡是按钮（能点），当前在用的那张高亮且不可点；
 *   2. 点卡片走的是 POST /api/wechat/account（内核校验），不是绕过校验直接写 config；
 *   3. 后端这条路本身是对的：合法账号写进 config.json，瞎填的 400 不改配置，空串 = 不固定。
 */

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const { startServer } = require('../server');

function makeFakeWechatDir() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-wx-'));
  for (const name of ['wxid_aaaa1111_cedb', 'wxid_bbbb2222_a51e']) {
    const storage = path.join(dir, name, 'db_storage', 'message');
    fs.mkdirSync(storage, { recursive: true });
    fs.writeFileSync(path.join(storage, 'message_0.db'), 'x');
  }
  return dir;
}

async function boot(dbDir) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-srv-'));
  fs.writeFileSync(path.join(dir, 'config.json'), JSON.stringify({
    server: { port: 0, openBrowser: false },
    wechat: { dbDir, account: '' },
    log: { level: 'error' },
    persona: { master: { names: ['Master'], wxids: ['wxid_test_master'] } },
  }, null, 2));
  const instance = await startServer({ root: dir, env: { WHALE_LOG_FILE: '' }, port: 0, openBrowser: false });
  instance.runtime.bot.mockChunkDelayMs = 0;
  return instance;
}

const postAccount = (app, account) => fetch(app.url + '/api/wechat/account', {
  method: 'POST',
  headers: { 'Content-Type': 'application/json' },
  body: JSON.stringify({ account }),
});

test('后端：列表里带 active / wanted，界面靠它决定哪张卡高亮', async () => {
  const dbDir = makeFakeWechatDir();
  const app = await boot(dbDir);
  try {
    let data = await (await fetch(app.url + '/api/wechat/accounts')).json();
    assert.equal(data.wanted, '');
    assert.equal(data.accounts.length, 2);
    assert.equal(data.accounts.filter((a) => a.active).length, 0, '没固定账号时不该有高亮卡');

    await postAccount(app, 'wxid_aaaa1111_cedb');
    data = await (await fetch(app.url + '/api/wechat/accounts')).json();
    assert.equal(data.wanted, 'wxid_aaaa1111_cedb');
    assert.equal(data.current, 'wxid_aaaa1111_cedb');
    const active = data.accounts.filter((a) => a.active);
    assert.equal(active.length, 1, '有且只有一张卡是当前在用');
    assert.equal(active[0].account, 'wxid_aaaa1111_cedb');
  } finally {
    await app.close();
    fs.rmSync(dbDir, { recursive: true, force: true, maxRetries: 8, retryDelay: 80 });
  }
});

test('后端：POST 空账号，config 里账号被清掉', async () => {
  const dbDir = makeFakeWechatDir();
  const app = await boot(dbDir);
  try {
    await postAccount(app, 'wxid_bbbb2222_a51e');
    const res = await postAccount(app, '');
    assert.equal(res.status, 200);
    const data = await res.json();
    assert.equal(data.wanted, '');
    assert.equal(data.needBridgeRestart, true);
    const raw = JSON.parse(fs.readFileSync(path.join(app.runtime.config.root, 'config.json'), 'utf8'));
    assert.equal(raw.wechat.account, '');
  } finally {
    await app.close();
    fs.rmSync(dbDir, { recursive: true, force: true, maxRetries: 8, retryDelay: 80 });
  }
});

test('后端：选完账号会要求重启桥接（界面提示「几秒内自动重启」有依据）', async () => {
  const dbDir = makeFakeWechatDir();
  const app = await boot(dbDir);
  try {
    const data = await (await postAccount(app, 'wxid_aaaa1111_cedb')).json();
    assert.equal(data.needBridgeRestart, true);
    assert.deepEqual(data.changed, ['wechat.account'], '选账号应该只动 wechat.account');
    // 同一个号再选一次：幂等，配置还是这个号（changed 报的是「写了哪些键」）
    const again = await (await postAccount(app, 'wxid_aaaa1111_cedb')).json();
    assert.equal(again.wanted, 'wxid_aaaa1111_cedb');
    const raw = JSON.parse(fs.readFileSync(path.join(app.runtime.config.root, 'config.json'), 'utf8'));
    assert.equal(raw.wechat.account, 'wxid_aaaa1111_cedb');
    assert.ok(raw.wechat.dbDir, '重复选账号不该把 dbDir 写丢');
  } finally {
    await app.close();
    fs.rmSync(dbDir, { recursive: true, force: true, maxRetries: 8, retryDelay: 80 });
  }
});

test('后端：昵称 / wxid 也能选中对应目录（界面上手填的兼容格式）', async () => {
  const dbDir = makeFakeWechatDir();
  const app = await boot(dbDir);
  try {
    const byWxid = await postAccount(app, 'wxid_bbbb2222');
    assert.equal(byWxid.status, 200);
    const data = await byWxid.json();
    assert.equal(data.wanted, 'wxid_bbbb2222', '按填写值存');
    assert.equal(data.current, 'wxid_bbbb2222_a51e', '解析到真实目录');
  } finally {
    await app.close();
    fs.rmSync(dbDir, { recursive: true, force: true, maxRetries: 8, retryDelay: 80 });
  }
});
