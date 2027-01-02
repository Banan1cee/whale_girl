'use strict';

const fs = require('node:fs');
const path = require('node:path');

const LINUX_WECHAT_VERSION = '4.1.13.29';
const FEATURE_STATUSES = new Set([
  'implemented',
  'backend-only',
  'not-implemented',
  'certification-required',
]);

function readCertification(root) {
  let raw;
  try {
    const file = path.join(root, 'linux', 'bridge-certification.json');
    raw = fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, '');
  } catch (error) {
    if (error && error.code === 'ENOENT') {
      return {
        verified: false,
        status: 'missing',
        reason: `Linux 微信桥认证文件缺失，需通过 ${LINUX_WECHAT_VERSION} 认证门禁`,
        value: null,
      };
    }
    return { verified: false, status: 'unreadable', reason: 'Linux 微信桥认证文件无法读取', value: null };
  }
  let value;
  try {
    value = JSON.parse(raw);
  } catch {
    return { verified: false, status: 'malformed', reason: 'Linux 微信桥认证文件不是有效 JSON', value: null };
  }
  if (!value || typeof value !== 'object' || Array.isArray(value)) {
    return { verified: false, status: 'malformed', reason: 'Linux 微信桥认证文件结构无效', value: null };
  }
  if (value.certified !== true) {
    return { verified: false, status: 'unverified', reason: 'Linux 微信桥认证文件未声明认证通过', value: null };
  }
  if (String(value.wechatVersion || '') !== LINUX_WECHAT_VERSION) {
    return {
      verified: false,
      status: 'version-mismatch',
      reason: `Linux 微信桥认证版本不是 ${LINUX_WECHAT_VERSION}`,
      value: null,
    };
  }
  return { verified: true, status: 'verified', reason: '', value };
}

function parityFailure(status, reason) {
  return {
    valid: false,
    complete: false,
    status,
    reason,
    backendOnly: [],
    notImplemented: [],
    certificationRequired: [],
    incomplete: [],
    count: 0,
  };
}

function readLegacyFeatureParity(root) {
  try {
    const file = path.join(root, 'linux', 'feature-parity.json');
    const value = JSON.parse(fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, ''));
    const features = Array.isArray(value.features) ? value.features : [];
    const incomplete = features
      .filter((item) => item && item.required === true && item.linux !== 'implemented')
      .map((item) => item.id)
      .filter(Boolean);
    return { complete: incomplete.length === 0, incomplete };
  } catch {
    return { complete: true, incomplete: [] };
  }
}

function readFeatureParity(root) {
  let raw;
  try {
    const file = path.join(root, 'linux', 'feature-parity.json');
    raw = fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, '');
  } catch (error) {
    if (error && error.code === 'ENOENT') {
      return parityFailure('missing', 'feature-parity.json 缺失，Linux 功能一致性无法确认');
    }
    return parityFailure('unreadable', 'feature-parity.json 无法读取，Linux 功能一致性无法确认');
  }
  let value;
  try {
    value = JSON.parse(raw);
  } catch {
    return parityFailure('malformed', 'feature-parity.json 不是有效 JSON');
  }
  if (!value || typeof value !== 'object' || Array.isArray(value)) {
    return parityFailure('malformed', 'feature-parity.json 结构无效');
  }
  if (!Array.isArray(value.features)) {
    return parityFailure('invalid', 'feature-parity.json 的 features 必须是数组');
  }
  if (value.features.length === 0) {
    return parityFailure('empty', 'feature-parity.json 没有功能条目');
  }
  const ids = new Set();
  const backendOnly = [];
  const notImplemented = [];
  const certificationRequired = [];
  const incomplete = [];
  for (const item of value.features) {
    if (!item || typeof item !== 'object' || Array.isArray(item)) {
      return parityFailure('invalid', 'feature-parity.json 包含畸形功能条目');
    }
    const id = typeof item.id === 'string' ? item.id.trim() : '';
    if (!id) return parityFailure('invalid', 'feature-parity.json 包含缺失 id 的功能条目');
    if (typeof item.required !== 'boolean' || typeof item.linux !== 'string' || !item.linux.trim()) {
      return parityFailure('invalid', `feature-parity.json 的功能条目 ${id} 结构无效`);
    }
    if (!FEATURE_STATUSES.has(item.linux)) {
      return parityFailure('invalid', `feature-parity.json 的功能条目 ${id} 使用了未知或空状态：${item.linux}`);
    }
    if (ids.has(id)) return parityFailure('invalid', `feature-parity.json 存在重复 id：${id}`);
    ids.add(id);
    if (item.linux === 'backend-only') backendOnly.push(id);
    if (item.linux === 'not-implemented') notImplemented.push(id);
    if (item.linux === 'certification-required') certificationRequired.push(id);
    if (item.required && item.linux !== 'implemented') incomplete.push(id);
  }
  const reasons = [];
  if (backendOnly.length) reasons.push(`仅后端准备：${backendOnly.join(', ')}`);
  if (notImplemented.length) reasons.push(`尚未实现：${notImplemented.join(', ')}`);
  if (certificationRequired.length) reasons.push(`待真实认证：${certificationRequired.join(', ')}`);
  return {
    valid: true,
    complete: incomplete.length === 0,
    status: incomplete.length === 0 ? 'complete' : 'incomplete',
    reason: reasons.join('；'),
    backendOnly,
    notImplemented,
    certificationRequired,
    incomplete,
    count: value.features.length,
  };
}

function linuxReasons(certification, featureParity) {
  const reasons = [];
  if (!featureParity.valid || !featureParity.complete) reasons.push(featureParity.reason);
  if (!certification.verified) reasons.push(certification.reason);
  return reasons.filter(Boolean).join('；');
}

function linuxClientVersion(env, certification) {
  const fromEnv = String(env.WHALE_WECHAT_CLIENT_VERSION || '').trim();
  if (fromEnv) return fromEnv;
  if (certification.verified) return String(certification.value.wechatVersion);
  return null;
}

function wechatBridgeStatus(runtime, env = process.env, platform = process.platform) {
  if (platform === 'win32') {
    const featureParity = readLegacyFeatureParity(runtime.config.root);
    return { backend: 'windows-uia', supported: true, clientVersion: null, reason: '', featureParity };
  }
  if (platform !== 'linux') {
    const featureParity = readLegacyFeatureParity(runtime.config.root);
    return {
      backend: 'unsupported',
      supported: false,
      clientVersion: null,
      reason: '当前系统不支持微信桥接',
      featureParity: { complete: false, incomplete: featureParity.incomplete },
    };
  }

  const featureParity = readFeatureParity(runtime.config.root);
  const cert = readCertification(runtime.config.root);
  const certification = {
    required: true,
    verified: cert.verified,
    status: cert.status,
    reason: cert.reason,
  };
  const supported = cert.verified && featureParity.complete;
  const runnable = featureParity.valid;
  const reason = linuxReasons(certification, featureParity);
  return {
    backend: 'linux-atspi',
    supported,
    runnable,
    clientVersion: linuxClientVersion(env, cert),
    reason,
    featureParity,
    certification,
    testBridge: {
      runnable,
      verified: false,
      reason: runnable ? '测试桥未运行验证' : (featureParity.reason || reason || '测试桥不可尝试启动'),
    },
  };
}

module.exports = { LINUX_WECHAT_VERSION, wechatBridgeStatus };
