'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { Gateway } = require('../src/adapters/gateway');
const { bridgeLine } = require('../src/services/envInfo');

function fixture() {
  return new Gateway({ platform: 'wechat' });
}

const ready = {
  uia: true, uia_state: 'ready', listener: true, ffmpeg: true,
  account_ok: true, account: 'demo-account', account_nick: 'demo-nick',
  account_wxid: 'demo-id', account_why: 'demo-reason', window: 'demo-window',
  wechat_pid: 1234, bridge_integrity: 'medium', wechat_integrity: 'medium',
};

test('心跳白名单在网关和模型视图保留每种 UIA 状态，待确认不复用上次可用', () => {
  const gateway = fixture();
  for (const [state, value] of Object.entries({
    ready: true, unknown: null, account_pending: null, window_unavailable: false,
    not_ready: false, timeout: null, checking: null, permission_mismatch: false, probe_error: null,
  })) {
    gateway.heartbeat(ready);
    gateway.heartbeat({ ...ready, uia: value, uia_state: state, listener: false });
    for (const view of [gateway.status().bridge, gateway.bridgeStatus()]) {
      assert.equal(view.online, true);
      assert.equal(view.uiaState, state);
      assert.equal(view.uia, value);
      assert.equal(view.listener, false);
    }
    assert.doesNotMatch(JSON.stringify(gateway.bridgeStatus()), /demo-|1234/);
  }
});

test('完整性只接收固定枚举，身份未确认时不能沿用微信权限或 PID', () => {
  const gateway = fixture();
  for (const level of ['low', 'medium', 'high', 'system', 'unknown']) {
    gateway.heartbeat({ ...ready, bridge_integrity: level, wechat_integrity: level });
    const view = gateway.status().bridge;
    assert.equal(view.bridgeIntegrity, level);
    assert.equal(view.wechatIntegrity, level);
  }
  for (const value of ['private-window', {}, ['high'], '__proto__', true, 123]) {
    gateway.heartbeat({ ...ready, uia_state: value, bridge_integrity: value, wechat_integrity: value });
    const view = gateway.status().bridge;
    assert.equal(view.bridgeIntegrity, 'unknown');
    assert.equal(view.wechatIntegrity, 'unknown');
    assert.equal(view.uiaState, 'unknown');
    assert.equal(view.uia, null);
  }
  gateway.heartbeat({ ...ready, account_ok: false });
  assert.equal(gateway.status().bridge.wechatPid, null);
  assert.equal(gateway.status().bridge.wechatIntegrity, 'unknown');
});

test('旧桥接和 Linux 布尔值仍可用，缺省或冲突的报告不能显示可用', () => {
  const gateway = fixture();
  for (const [value, state] of [[true, 'ready'], [false, 'not_ready'], [null, 'unknown']]) {
    gateway.heartbeat({ uia: value, listener: false, rest: true });
    const view = gateway.status().bridge;
    assert.equal(view.uia, value);
    assert.equal(view.uiaState, state);
    assert.equal(view.listener, false);
    assert.equal(view.rest, true);
  }
  gateway.heartbeat(ready);
  gateway.heartbeat({ uia_state: 'checking', uia: true });
  assert.equal(gateway.status().bridge.uia, null);
  gateway.heartbeat({ uia_state: 'ready', uia: false });
  assert.notEqual(gateway.status().bridge.uiaState, 'ready');
  gateway.heartbeat({});
  const view = gateway.status().bridge;
  assert.equal(view.uia, null);
  assert.equal(view.listener, null);
  assert.equal(view.accountOk, null);
  assert.equal(view.account, '');
  assert.equal(view.window, '');
});

test('本地微信入站不能续期过期心跳、进程、权限与旧账号，重新心跳后恢复', async (t) => {
  const gateway = fixture();
  let now = 100000;
  t.mock.method(Date, 'now', () => now);
  const inbound = () => gateway.handleInbound({ no_reply: true }, { local: true });
  await inbound();
  assert.equal(gateway.status().bridge.lastSeenSec, null);
  gateway.heartbeat(ready);
  for (const seconds of [15, 30, 45]) {
    now += 15000;
    await inbound();
    assert.equal(gateway.status().bridge.lastSeenSec, seconds);
    assert.equal(gateway.bridgeStatus().online, true);
  }
  now += 1000;
  await inbound();
  const view = gateway.status().bridge;
  assert.equal(view.online, false);
  assert.equal(view.lastSeenSec, 46);
  assert.equal(view.accountStale, true);
  assert.equal(gateway.bridgeStatus().online, false);
  for (const key of ['uia', 'uiaState', 'listener', 'accountOk', 'wechatPid', 'bridgeIntegrity', 'wechatIntegrity']) {
    assert.equal(view[key], null, key);
  }
  assert.doesNotMatch(JSON.stringify(view), /demo-/);
  gateway.heartbeat(ready);
  assert.equal(gateway.status().bridge.wechatPid, 1234);
  assert.equal(gateway.status().bridge.lastSeenSec, 0);
});

test('模型提示区分探测、监听与权限，不从 UIA 状态推断发送结论', () => {
  const describe = (status) => bridgeLine({ bridgeStatus: { online: true, ...status } });
  assert.doesNotMatch(describe({ uia: false }), /发不出去|不能发送|无法发送/);
  assert.match(describe({ uiaState: 'checking' }), /检查中|探测中/);
  assert.match(describe({ uiaState: 'permission_mismatch', uia: false }), /权限/);
  assert.match(describe({ uiaState: 'account_pending', listener: true }), /账号/);
  assert.match(describe({ uiaState: 'ready', uia: true, listener: false }), /监听.*停止/);
  assert.doesNotMatch(describe({ online: false, uiaState: 'ready', uia: true }), /UIA/);
  assert.doesNotMatch(describe({ uiaState: 'private-state' }), /private-state/);
});

test('旧版微信仍按心跳判断状态，其他渠道的本地入站保留原有活动语义', async () => {
  const gateway = new Gateway({ platform: 'other' });
  await gateway.handleInbound({ no_reply: true }, { local: true });
  assert.equal(gateway.bridgeStatus().online, true);
  const legacy = fixture();
  legacy.heartbeat({ uia: true, listener: true, account_ok: true });
  assert.equal(legacy.status().bridge.uia, true);
  assert.equal(legacy.status().bridge.accountOk, true);
});
