'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');

const { Gateway } = require('../src/adapters/gateway');
const { DEFAULT_CONFIG } = require('../src/infra/config');

function makeGateway({ config = DEFAULT_CONFIG, handle } = {}) {
  const seen = [];
  const bot = {
    config,
    handle: handle || (async () => ({ action: 'ignore', reason: 'test' })),
  };
  const gateway = new Gateway({
    platform: 'wechat',
    logger: null,
    bot,
    chat: {
      handle: async (msg, options) => {
        seen.push(options || {});
        return (handle || (async () => ({ action: 'ignore', reason: 'test' })))(msg, options);
      },
    },
    options: { enabled: true, inboundToken: '', outboundUrl: '' },
  });
  return { gateway, bot, seen };
}

test('权限诊断只使用在线心跳上的有效 PID 和明确的桥接权限', () => {
  const { gateway } = makeGateway();
  const status = () => gateway.status().bridge;
  gateway.heartbeat({ account_ok: true, wechat_pid: 1234, bridge_elevated: false });
  assert.equal(status().wechatPid, 1234);
  assert.equal(status().bridgeElevated, false);

  gateway.heartbeat({ account_ok: false, wechat_pid: 1234, bridge_elevated: 'true' });
  assert.equal(status().wechatPid, null);
  assert.equal(status().bridgeElevated, null);

  gateway.heartbeat({ account_ok: true, wechat_pid: 1234, bridge_elevated: true });
  gateway.bridge.lastSeen = 0;
  assert.equal(status().wechatPid, null);
  assert.equal(status().bridgeElevated, null);
});
