'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { wechatBridgeStatus, LINUX_WECHAT_VERSION } = require('../src/services/platformStatus');

function runtime(root) {
  return { config: { root } };
}

function tempRoot(t, prefix) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), prefix));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  fs.mkdirSync(path.join(root, 'linux'));
  return root;
}

function writeParity(root, value) {
  fs.writeFileSync(
    path.join(root, 'linux', 'feature-parity.json'),
    typeof value === 'string' ? value : JSON.stringify(value),
  );
}

function writeCert(root, value) {
  fs.writeFileSync(
    path.join(root, 'linux', 'bridge-certification.json'),
    typeof value === 'string' ? value : JSON.stringify(value),
  );
}

test('Windows 缺 feature-parity 时保持原输出形状且 complete=true', (t) => {
  const root = tempRoot(t, 'whale-win-shape-');
  const status = wechatBridgeStatus(runtime(root), {}, 'win32');
  assert.deepEqual(Object.keys(status).sort(), [
    'backend',
    'clientVersion',
    'featureParity',
    'reason',
    'supported',
  ]);
  assert.equal(status.backend, 'windows-uia');
  assert.equal(status.supported, true);
  assert.equal(status.clientVersion, null);
  assert.deepEqual(status.featureParity, { complete: true, incomplete: [] });
});

test('Windows 有效 feature-parity 仍按原逻辑计算缺口', (t) => {
  const root = tempRoot(t, 'whale-win-parity-');
  writeParity(root, {
    features: [
      { id: 'status', required: true, linux: 'implemented' },
      { id: 'voice-send', required: true, linux: 'certification-required' },
    ],
  });
  const status = wechatBridgeStatus(runtime(root), {}, 'win32');
  assert.deepEqual(Object.keys(status).sort(), [
    'backend',
    'clientVersion',
    'featureParity',
    'reason',
    'supported',
  ]);
  assert.deepEqual(status.featureParity, { complete: false, incomplete: ['voice-send'] });
});

test('非 Linux 不支持分支不暴露 Linux 专用认证字段', (t) => {
  const root = tempRoot(t, 'whale-other-shape-');
  const status = wechatBridgeStatus(runtime(root), {}, 'darwin');
  assert.deepEqual(Object.keys(status).sort(), [
    'backend',
    'clientVersion',
    'featureParity',
    'reason',
    'supported',
  ]);
  assert.equal(status.backend, 'unsupported');
  assert.deepEqual(status.featureParity, { complete: false, incomplete: [] });
});

test('Linux feature-parity 缺失、空数组和 JSON 畸形均 fail-closed', (t) => {
  const cases = [
    { name: 'missing', write: () => {}, status: 'missing' },
    { name: 'empty', write: (root) => writeParity(root, { features: [] }), status: 'empty' },
    { name: 'malformed', write: (root) => writeParity(root, '{'), status: 'malformed' },
  ];
  for (const item of cases) {
    const root = tempRoot(t, `whale-linux-${item.name}-`);
    item.write(root);
    const status = wechatBridgeStatus(runtime(root), {}, 'linux');
    assert.equal(status.supported, false, item.name);
    assert.equal(status.runnable, false, item.name);
    assert.equal(status.clientVersion, null, item.name);
    assert.equal(status.featureParity.complete, false, item.name);
    assert.equal(status.featureParity.status, item.status, item.name);
  }
});

test('Linux feature-parity 条目畸形、features 非数组或重复 id 时 fail-closed', (t) => {
  const cases = [
    { name: 'non-array', value: { features: {} } },
    { name: 'malformed-entry', value: { features: [null] } },
    { name: 'missing-id', value: { features: [{ required: true, linux: 'implemented' }] } },
    { name: 'unknown-status', value: { features: [{ id: 'status', required: true, linux: 'partial' }] } },
    {
      name: 'duplicate-id',
      value: {
        features: [
          { id: 'status', required: true, linux: 'implemented' },
          { id: 'status', required: true, linux: 'implemented' },
        ],
      },
    },
  ];
  for (const item of cases) {
    const root = tempRoot(t, `whale-linux-${item.name}-`);
    writeParity(root, item.value);
    const status = wechatBridgeStatus(runtime(root), {}, 'linux');
    assert.equal(status.featureParity.complete, false, item.name);
    assert.equal(status.featureParity.status, 'invalid', item.name);
    assert.equal(status.runnable, false, item.name);
    assert.equal(status.supported, false, item.name);
  }
});

test('Linux runnable 只表示可尝试启动，且 clientVersion 不用目标版本冒充', (t) => {
  const root = tempRoot(t, 'whale-linux-attempt-');
  writeParity(root, {
    features: [
      { id: 'status', required: true, linux: 'implemented' },
      { id: 'voice-send', required: true, linux: 'not-implemented' },
    ],
  });
  const status = wechatBridgeStatus(runtime(root), { WHALE_LINUX_BRIDGE_READY: '1' }, 'linux');
  assert.equal(status.clientVersion, null);
  assert.equal(status.runnable, true);
  assert.equal(status.supported, false);
  assert.deepEqual(status.featureParity.backendOnly, []);
  assert.deepEqual(status.featureParity.notImplemented, ['voice-send']);
  assert.deepEqual(status.featureParity.certificationRequired, []);
  assert.deepEqual(status.featureParity.incomplete, ['voice-send']);
  assert.match(status.featureParity.reason, /尚未实现/);
  assert.equal(status.testBridge.runnable, true);
  assert.equal(status.testBridge.verified, false);
  assert.match(status.testBridge.reason, /未运行验证/);
  assert.doesNotMatch(status.testBridge.reason, /可运行测试桥|已就绪/);
});

test('Linux backend-only、not-implemented 和 certification-required 分类可区分', (t) => {
  const root = tempRoot(t, 'whale-linux-categories-');
  writeParity(root, {
    features: [
      { id: 'status', required: true, linux: 'implemented' },
      { id: 'plugins', required: true, linux: 'backend-only' },
      { id: 'mention-send', required: true, linux: 'not-implemented' },
      { id: 'text-send', required: true, linux: 'certification-required' },
    ],
  });
  const status = wechatBridgeStatus(runtime(root), {}, 'linux');
  assert.equal(status.supported, false);
  assert.equal(status.runnable, true);
  assert.deepEqual(status.featureParity.backendOnly, ['plugins']);
  assert.deepEqual(status.featureParity.notImplemented, ['mention-send']);
  assert.deepEqual(status.featureParity.certificationRequired, ['text-send']);
  assert.deepEqual(status.featureParity.incomplete, ['plugins', 'mention-send', 'text-send']);
  assert.match(status.featureParity.reason, /仅后端准备/);
  assert.match(status.featureParity.reason, /尚未实现/);
  assert.match(status.featureParity.reason, /待真实认证/);
});

test('Linux env clientVersion 可上报，但 WHALE_LINUX_BRIDGE_READY 不能绕过认证', (t) => {
  const root = tempRoot(t, 'whale-linux-env-');
  writeParity(root, {
    features: [{ id: 'status', required: true, linux: 'implemented' }],
  });
  const status = wechatBridgeStatus(runtime(root), {
    WHALE_LINUX_BRIDGE_READY: '1',
    WHALE_WECHAT_CLIENT_VERSION: '4.1.13.30',
  }, 'linux');
  assert.equal(status.clientVersion, '4.1.13.30');
  assert.equal(status.supported, false);
  assert.equal(status.certification.verified, false);
});

test('Linux 完整 parity 加真实认证才 supported，测试桥仍标记未实测', (t) => {
  const root = tempRoot(t, 'whale-linux-supported-');
  writeParity(root, {
    features: [{ id: 'status', required: true, linux: 'implemented' }],
  });
  writeCert(root, { certified: true, wechatVersion: LINUX_WECHAT_VERSION });
  const status = wechatBridgeStatus(runtime(root), {}, 'linux');
  assert.equal(status.featureParity.complete, true);
  assert.deepEqual(status.featureParity.backendOnly, []);
  assert.deepEqual(status.featureParity.notImplemented, []);
  assert.deepEqual(status.featureParity.certificationRequired, []);
  assert.equal(status.supported, true);
  assert.equal(status.clientVersion, LINUX_WECHAT_VERSION);
  assert.equal(status.certification.required, true);
  assert.equal(status.certification.verified, true);
  assert.equal(status.testBridge.runnable, true);
  assert.equal(status.testBridge.verified, false);
  assert.match(status.testBridge.reason, /未运行验证/);
});

test('Linux 认证版本不符或畸形时 supported=false', (t) => {
  const root = tempRoot(t, 'whale-linux-cert-invalid-');
  writeParity(root, {
    features: [{ id: 'status', required: true, linux: 'implemented' }],
  });
  writeCert(root, { certified: true, wechatVersion: '9.9.9' });
  let status = wechatBridgeStatus(runtime(root), {}, 'linux');
  assert.equal(status.supported, false);
  assert.equal(status.clientVersion, null);
  assert.equal(status.certification.status, 'version-mismatch');
  writeCert(root, '{');
  status = wechatBridgeStatus(runtime(root), {}, 'linux');
  assert.equal(status.supported, false);
  assert.equal(status.certification.status, 'malformed');
});
