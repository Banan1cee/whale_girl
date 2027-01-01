'use strict';

/**
 * Issue #331：内核按 msgId 的送达四态、桥接 delivery-ack 回写与对账补答。
 * 这里走真实 HTTP 路由与临时数据目录，不用真实聊天数据。
 */
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { startServer } = require('../server');
const { Gateway } = require('../src/adapters/gateway');

const TOKEN = 'receipt-test-token';
const opened = new Set();
const account = { account_wxid: 'fixture-local-owner', account_ok: true };

async function boot() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-receipt-'));
  fs.writeFileSync(path.join(root, 'config.json'), JSON.stringify({
    server: { port: 0, openBrowser: false },
    gateway: { wechat: { enabled: true, inboundToken: TOKEN, outboundUrl: '' } },
  }));
  const app = await startServer({ root, env: { WHALE_LOG_FILE: '' }, port: 0, openBrowser: false });
  app.runtime.bot.mockChunkDelayMs = 0;
  app.runtime.gateways.get('wechat').heartbeat(account);
  opened.add(app);
  return { app, root };
}

test.after(async () => {
  for (const app of opened) { try { await app.close(); } catch { /* 已关闭 */ } }
  opened.clear();
});

const headers = { 'content-type': 'application/json', 'x-bot-token': TOKEN, 'x-whale-bridge': '1' };
async function reply(app, msgId) {
  const res = await fetch(app.url + '/webhook/wechat', {
    method: 'POST', headers,
    body: JSON.stringify({ chat_id: 'fixture-chat', chat_type: 'private', sender_id: 'fixture-user', sender_name: '小明', text: '在吗', msg_id: msgId }),
  });
  return res.json();
}
async function status(app, msgId, extra = {}) {
  const res = await fetch(app.url + '/api/bridge/message-status?msgId=' + encodeURIComponent(msgId), { headers: { ...headers, ...extra } });
  return { status: res.status, body: await res.json() };
}
async function ack(app, body, extra = {}) {
  const res = await fetch(app.url + '/api/bridge/delivery-ack', {
    method: 'POST', headers: { ...headers, ...extra }, body: JSON.stringify(body),
  });
  return { status: res.status, body: await res.json() };
}

test('送达四态：pending → done，终态不可降级，重复回执幂等', async t => {
  const { app } = await boot();
  t.after(() => app.close());
  const first = await reply(app, 'receipt-done-1');
  assert.match(first.deliveryId, /^[a-f0-9]{32}$/);
  let out = await status(app, 'receipt-done-1');
  assert.equal(out.status, 200);
  assert.equal(out.body.status, 'pending');
  assert.equal(out.body.msgId, 'receipt-done-1');
  out = await ack(app, { msgId: 'receipt-done-1', deliveryId: first.deliveryId, status: 'done', note: 'sent' });
  assert.deepEqual(out.body, { ok: true, msgId: 'receipt-done-1', status: 'done', note: 'sent' });
  out = await status(app, 'receipt-done-1');
  assert.equal(out.body.status, 'done');
  assert.equal(out.body.note, 'sent');
  // 已确认送达后，迟到的 uncertain/failed 不能把它改回去。
  assert.equal((await ack(app, { msgId: 'receipt-done-1', deliveryId: first.deliveryId, status: 'uncertain' })).body.status, 'done');
  assert.equal((await ack(app, { msgId: 'receipt-done-1', deliveryId: first.deliveryId, status: 'failed' })).body.status, 'done');
  assert.equal((await ack(app, { msgId: 'receipt-done-1', deliveryId: first.deliveryId, status: 'done', note: 'again' })).body.status, 'done');
  assert.equal((await status(app, 'receipt-done-1')).body.note, 'sent');
  // 旧 delivery-fail 的迟到失败同样不能覆盖已确认的 done。
  const late = await fetch(app.url + '/api/bridge/delivery-fail', {
    method: 'POST', headers, body: JSON.stringify({ deliveryId: first.deliveryId, reason: 'text_not_sent' }),
  });
  assert.equal(late.status, 200);
  assert.equal((await status(app, 'receipt-done-1')).body.status, 'done');
});

test('送达四态：只靠 deliveryId 也能回写，uncertain 可由后到的确证改成 done', async t => {
  const { app } = await boot();
  t.after(() => app.close());
  const first = await reply(app, 'receipt-uncertain-1');
  let out = await ack(app, { deliveryId: first.deliveryId, status: 'uncertain', note: 'text_unconfirmed' });
  assert.equal(out.body.msgId, 'receipt-uncertain-1');
  assert.equal((await status(app, 'receipt-uncertain-1')).body.status, 'uncertain');
  out = await ack(app, { deliveryId: first.deliveryId, status: 'done', note: 'db_confirmed' });
  assert.equal(out.body.status, 'done');
  assert.equal((await status(app, 'receipt-uncertain-1')).body.status, 'done');
  // 未知 msgId 只报 pending，绝不能假装 done/failed。
  out = await status(app, 'never-seen');
  assert.equal(out.status, 200);
  assert.equal(out.body.status, 'pending');
  assert.equal(out.body.known, false);
});

test('旧 delivery-fail 回执同步到送达台账，失败确定为 failed、未确认为 uncertain', async t => {
  const { app } = await boot();
  t.after(() => app.close());
  const a = await reply(app, 'receipt-fail-1');
  const b = await reply(app, 'receipt-fail-2');
  const c = await reply(app, 'receipt-fail-3');
  const fail = body => fetch(app.url + '/api/bridge/delivery-fail', { method: 'POST', headers, body: JSON.stringify(body) });
  assert.equal((await fail({ deliveryId: a.deliveryId, reason: 'text_not_sent' })).status, 200);
  assert.equal((await fail({ deliveryId: b.deliveryId, reason: 'text_unconfirmed' })).status, 200);
  // 首段已发、次段未发时无法证明零提交，只能记 uncertain，绝不整条补答。
  assert.equal((await fail({ deliveryId: c.deliveryId, reason: 'text_partially_sent' })).status, 200);
  assert.equal((await status(app, 'receipt-fail-1')).body.status, 'failed');
  assert.equal((await status(app, 'receipt-fail-2')).body.status, 'uncertain');
  assert.equal((await status(app, 'receipt-fail-3')).body.status, 'uncertain');
  assert.equal((await status(app, 'receipt-fail-3')).body.note, 'text_partially_sent');
});

test('delivery-ack 与 message-status 只认本机桥接凭据，并校验输入', async t => {
  const { app } = await boot();
  t.after(() => app.close());
  const first = await reply(app, 'receipt-auth-1');
  for (const extra of [{ 'x-bot-token': 'wrong' }, { 'x-whale-bridge': '0' }]) {
    assert.equal((await ack(app, { deliveryId: first.deliveryId, status: 'done' }, extra)).status, 403);
    assert.equal((await status(app, 'receipt-auth-1', extra)).status, 403);
  }
  assert.equal((await ack(app, { deliveryId: first.deliveryId, status: 'sent' })).status, 400);
  assert.equal((await ack(app, { deliveryId: first.deliveryId, status: 'done', msgId: 'x'.repeat(201) })).status, 400);
  assert.equal((await ack(app, { deliveryId: 'not-a-delivery-id', status: 'done' })).status, 400);
  assert.equal((await ack(app, { deliveryId: '0'.repeat(32), status: 'done' })).status, 404);
  assert.equal((await status(app, 'receipt-auth-1')).body.status, 'pending', '无效回执不能改动台账');
  const res = await fetch(app.url + '/api/bridge/message-status', { headers });
  assert.equal(res.status, 400, '缺少 msgId 的查询应返回 400');
});

test('送达台账落盘：内核重启后仍可按 msgId 查到真实状态，且不含正文', async t => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-receipt-ledger-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const ledgerPath = path.join(dir, 'bridge-deliveries.json');
  const first = new Gateway({ platform: 'wechat', options: { inboundToken: TOKEN }, ledgerPath });
  const id = first.issueDeliveryId('receipt-persist-1');
  assert.equal(first.messageStatusById('receipt-persist-1').status, 'pending');
  assert.equal(first.ackDelivery({ deliveryId: id, msgId: 'receipt-persist-1', status: 'done', note: 'sent' }).status, 'done');
  assert.ok(fs.existsSync(ledgerPath));
  const saved = fs.readFileSync(ledgerPath, 'utf8');
  assert.ok(!saved.includes('在吗'));
  const second = new Gateway({ platform: 'wechat', options: { inboundToken: TOKEN }, ledgerPath });
  assert.equal(second.messageStatusById('receipt-persist-1').status, 'done');
  // 新一次尝试必须回到 pending，旧回执不能覆盖新单。
  const next = second.issueDeliveryId('receipt-persist-1');
  assert.notEqual(next, id);
  assert.equal(second.messageStatusById('receipt-persist-1').status, 'pending');
  assert.equal(second.ackDelivery({ deliveryId: id, msgId: 'receipt-persist-1', status: 'failed' }).status, 'pending', '旧 deliveryId 的迟到回执不能覆盖新尝试');
  assert.equal(second.ackDelivery({ deliveryId: next, msgId: 'receipt-persist-1', status: 'failed' }).status, 'failed');
});

test('确定失败后的重投带 msg_id/note 绕过查重补答，但不重放落库和命令副作用', async t => {
  const { app } = await boot();
  t.after(() => app.close());
  const wire = (extra = {}) => fetch(app.url + '/webhook/wechat', {
    method: 'POST', headers,
    body: JSON.stringify({ chat_id: 'fixture-replay', chat_type: 'private', sender_id: 'fixture-user', sender_name: '小明', text: '在吗', msg_id: 'receipt-replay-1', ...extra }),
  }).then(r => r.json());
  const first = await wire();
  assert.equal(first.action, 'reply');
  const dup = await wire();
  assert.equal(dup.action, 'ignore');
  assert.equal(dup.reason, 'duplicate');
  const claim = { note: 'replay_confirmed_failure', replayDeliveryId: first.deliveryId };
  assert.equal((await wire(claim)).action, 'ignore', '未确认失败，不能仅凭 note 再投');
  assert.equal((await ack(app, { deliveryId: first.deliveryId, status: 'failed', note: 'text_not_sent' })).body.status, 'failed');
  const replay = await wire(claim);
  assert.equal(replay.action, 'reply', '确定失败后的补答不应被当成普通重复消息吞掉');
  assert.equal(replay.reply, first.reply);
  assert.deepEqual(replay.bubbles, first.bubbles);
  assert.notEqual(replay.deliveryId, first.deliveryId);
  assert.equal((await wire(claim)).action, 'ignore');
  const key = app.runtime.bot.sessionKey(app.runtime.bot.normalize({ platform: 'wechat', chatId: 'fixture-replay', chatType: 'private' }));
  const users = app.runtime.bot.store.messages(key, 20).filter(m => m.role === 'user' && m.msgId === 'receipt-replay-1');
  assert.equal(users.length, 1, '补答不能把同一条用户消息再落一次库');
  assert.equal(app.runtime.bot.store.messages(key, 20).filter(m => m.role === 'assistant').length, 1);
  // 同 msgId 换正文仍按普通重复吞掉，不能靠改文字重复生成回复。
  const noNote = await wire({ msg_id: 'receipt-replay-2', text: '在吗？' });
  assert.equal(noNote.action, 'reply');
  const changed = await wire({ msg_id: 'receipt-replay-2', text: '在吗' });
  assert.equal(changed.action, 'ignore');
  assert.equal(changed.reason, 'duplicate');
  assert.equal(noNote.action, 'reply');
  const spoof = await fetch(app.url + '/webhook/wechat', {
    method: 'POST', headers: { 'content-type': 'application/json', 'x-bot-token': TOKEN },
    body: JSON.stringify({ chat_id: 'fixture-replay', chat_type: 'private', sender_id: 'fixture-user', text: '在吗', msg_id: 'receipt-replay-1', note: 'replay_confirmed_failure', local: false }),
  }).then(r => r.json());
  assert.equal(spoof.action, 'ignore', '非本地桥接请求不能声明补答');
});

test('补答必须绑定原会话、发送者、内容、桥接凭据与当前投递，只复用一次已存文字', async t => {
  const { app, root } = await boot();
  t.after(() => app.close());
  const msgId = 'retry-identity';
  const first = await reply(app, msgId);
  const gateway = app.runtime.gateways.get('wechat');
  const wire = (extra = {}, requestHeaders = headers) => fetch(app.url + '/webhook/wechat', {
    method: 'POST', headers: requestHeaders,
    body: JSON.stringify({ chat_id: 'fixture-chat', chat_type: 'private', sender_id: 'fixture-user',
      text: '在吗', msg_id: msgId, replayDeliveryId: first.deliveryId, note: 'replay_confirmed_failure', ...extra }),
  }).then(r => r.json());
  assert.equal(gateway.reportDelivery(first.deliveryId, 'text_not_sent'), true);
  const botCalls = t.mock.method(app.runtime.bot, 'handle');
  for (const change of [{ chat_id: 'another-chat' }, { chat_type: 'group' }, { sender_id: 'another' },
    { text: 'changed' }, { msg_id: 'unrelated' }, { replayDeliveryId: '0'.repeat(32) }, { replayDeliveryId: '' }]) {
    assert.equal((await wire(change)).action, 'ignore', Object.keys(change)[0]);
  }
  assert.equal((await wire({ local: true }, { ...headers, 'x-whale-bridge': '0' })).action, 'ignore');
  gateway.heartbeat({ account_wxid: 'other-owner', account_ok: true });
  assert.equal((await wire()).action, 'ignore');
  gateway.heartbeat({});
  assert.equal((await wire()).action, 'ignore', '缺少账号的心跳不能放行补答');
  gateway.heartbeat({ ...account, account_ok: null });
  assert.equal((await wire()).action, 'ignore', '账号未核验时不能仅凭相同标识放行');
  gateway.heartbeat(account);
  gateway.bridge.lastSeen -= 60000;
  assert.equal((await wire()).action, 'ignore', '过期心跳不能授权补答');
  gateway.heartbeat(account);
  assert.equal((await status(app, msgId)).body.status, 'failed');
  assert.equal((await status(app, msgId, { 'x-whale-delivery': '0'.repeat(32) })).body.known, false);
  const oldGroups = app.runtime.bot.config.group;
  app.runtime.bot.config.group = { ...oldGroups, mutedGroups: ['fixture-chat'] };
  assert.equal((await wire()).action, 'ignore', '后来撤销发言权限不能补发');
  app.runtime.bot.config.group = oldGroups;
  const results = await Promise.all([wire(), wire()]);
  assert.deepEqual(results.map(r => r.action).sort(), ['ignore', 'reply']);
  const second = results.find(r => r.action === 'reply');
  assert.equal(second.reply, first.reply);
  assert.equal(second.sticker, undefined);
  assert.equal(second.pat, undefined);
  assert.equal(botCalls.mock.callCount(), 0, '不能再触发插件、指令、提醒、模型或落库');
  assert.equal(gateway.reportDelivery(second.deliveryId, 'text_not_sent'), true);
  assert.equal((await wire()).action, 'ignore', '第一轮旧请求不能消耗第二轮失败');
  assert.equal((await wire({ replayDeliveryId: second.deliveryId })).action, 'reply');
  const saved = fs.readFileSync(path.join(root, 'data', 'bridge-deliveries.json'), 'utf8');
  for (const value of ['fixture-chat', 'fixture-user', first.reply, '在吗']) assert.equal(saved.includes(value), false);
});

test('重启后核对失败单，不重跑业务管线，清空聊天后不再补答', async t => {
  const { app, root } = await boot();
  t.after(() => app.close());
  for (const id of ['reboot-replay', 'erased-replay']) {
    const first = await reply(app, id);
    await ack(app, { deliveryId: first.deliveryId, status: 'failed', note: 'text_not_sent' });
    const gateway = new Gateway({ platform: 'wechat', bot: app.runtime.bot, options: { inboundToken: TOKEN },
      ledgerPath: path.join(root, 'data', 'bridge-deliveries.json') });
    gateway.heartbeat(account);
    const input = { chat_id: 'fixture-chat', sender_id: 'fixture-user', text: '在吗',
      msg_id: id, note: 'replay_confirmed_failure', replayDeliveryId: first.deliveryId };
    if (id === 'erased-replay') t.mock.method(app.runtime.bot.store, 'messages', () => []);
    const replay = await gateway.handleInbound(input, { local: true, trustedBridge: true });
    assert.equal(replay.action, id === 'erased-replay' ? 'ignore' : 'reply');
    if (replay.action === 'reply') {
      assert.equal(replay.reply, first.reply);
      const again = new Gateway({ platform: 'wechat', bot: app.runtime.bot, ledgerPath: gateway.ledgerPath });
      again.heartbeat(account);
      assert.equal((await again.handleInbound(input, { local: true, trustedBridge: true })).action, 'ignore');
    }
  }
});

test('未绑定或过期的账号不得创建可重放凭据，正常首次应答不受影响', async t => {
  const { app } = await boot();
  t.after(() => app.close());
  const gateway = app.runtime.gateways.get('wechat');
  for (const [id, info] of [
    ['unverified', { account_wxid: account.account_wxid }],
    ['missing-id', { account_ok: true }],
    ['expired-account', account],
  ]) {
    gateway.heartbeat(info);
    if (id === 'expired-account') gateway.bridge.lastSeen -= 60000;
    const first = await reply(app, id);
    assert.equal(first.action, 'reply');
    assert.equal(gateway.deliveryLedger.get(id).binding, '', id);
  }
});

test('错误单号、缺失投递编号、混用 URL 凭据均不能伪造失败，临时说明不落盘', async t => {
  const { app, root } = await boot();
  t.after(() => app.close());
  const msgId = 'ack-guard';
  const first = await reply(app, msgId);
  assert.equal((await ack(app, { msgId, status: 'failed' })).status, 400);
  assert.equal((await ack(app, { msgId: 'wrong-id', deliveryId: first.deliveryId, status: 'failed' })).status, 404);
  const spoof = await fetch(app.url + '/api/bridge/delivery-ack?token=' + TOKEN, {
    method: 'POST', headers: { ...headers, 'x-bot-token': 'wrong' },
    body: JSON.stringify({ deliveryId: first.deliveryId, status: 'failed' }),
  });
  assert.equal(spoof.status, 403);
  assert.equal((await status(app, msgId)).body.status, 'pending');
  const note = 'fixture-text-not-for-ledger';
  await ack(app, { msgId, deliveryId: first.deliveryId, status: 'uncertain', note });
  assert.equal(fs.readFileSync(path.join(root, 'data', 'bridge-deliveries.json'), 'utf8').includes(note), false);
});

test('部分已发不能被迟到失败降级，重复回执不刷新保留时限', () => {
  const g = new Gateway({ platform: 'wechat' });
  const msgId = 'partial-receipt';
  const id = g.issueDeliveryId(msgId);
  assert.equal(g.reportDelivery(id, 'text_partially_sent'), true);
  g.ackDelivery({ deliveryId: id, msgId, status: 'failed', note: 'text_not_sent' });
  assert.equal(g.messageStatusById(msgId).status, 'uncertain');
  const id2 = g.issueDeliveryId('stale');
  g.ackDelivery({ deliveryId: id2, status: 'done', note: 'sent' });
  const saved = g.deliveryLedger.get('stale');
  saved.updatedAt -= 10000;
  g.ackDelivery({ deliveryId: id2, status: 'done', note: 'again' });
  assert.equal(g.messageStatusById('stale').updatedAt, saved.updatedAt);
  saved.updatedAt -= 8 * 86400000;
  assert.equal(g.messageStatusById('stale').known, false);
});

test('台账落盘失败不能把尚未持久化的终态当作已确认', t => {
  const g = new Gateway({ platform: 'wechat' });
  const id = g.issueDeliveryId('persist-done');
  t.mock.method(g, '_saveDeliveryLedger', () => false);
  const ack = { msgId: 'persist-done', deliveryId: id, status: 'done', note: 'sent' };
  assert.equal(g.ackDelivery(ack), null);
  assert.equal(g.messageStatusById('persist-done').status, 'pending');
  assert.equal(g.ackDelivery(ack), null);
});
