'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { compareVersions, parseVersion } = require('./version-policy');
const { resolvePlatform } = require('./platform-version');

function publishedVersion(manifest) {
  // 旧启动器的 latest 可能被固定，和 Flutter 使用同一个正式版本字段。
  const version = parseVersion(manifest.brand_latest ?? manifest.latest).version;
  if ((manifest.target != null && manifest.target !== version)
      || (manifest.channel != null && manifest.channel !== 'stable')
      || (manifest.tag != null && manifest.tag !== 'windows-v' + version)) {
    throw new Error('请核对 Windows 正式清单的版本、目标、标签和渠道');
  }
  return version;
}

function windowsPackagePlan({ version, runtimeId, manifest, preview = false }) {
  if (typeof runtimeId !== 'string' || !/^[a-f0-9]{64}$/.test(runtimeId)) {
    throw new Error('当前运行库标识无效，请先核对 runtime/runtime-id.txt');
  }
  const fullOnly = reason => ({ buildSlim: false, runtimeId, reason });
  if (preview) return fullOnly('内测只提供完整包');

  // 未正式发布的中间版本可能已经更换过环境，不能只比较上一提交或版本号。
  let previous;
  try { previous = publishedVersion(manifest); }
  catch { return fullOnly('无法确认上一 Windows 正式版'); }
  if (manifest.platform !== 'windows' || manifest.channel !== 'stable' ||
      manifest.tag !== 'windows-v' + previous || compareVersions(version, previous) <= 0) {
    return fullOnly('缺少可比较的上一 Windows 正式版');
  }
  if (manifest.runtime_id !== runtimeId) {
    return fullOnly(`与正式版 ${previous} 的运行库标识不同或旧标识缺失`);
  }
  return { buildSlim: true, runtimeId, reason: `与正式版 ${previous} 的 Node、Python、FFmpeg 版本一致` };
}

function readWindowsPackagePlan(root = path.resolve(__dirname, '..')) {
  return windowsPackagePlan({
    version: resolvePlatform('windows', {}, root).version,
    runtimeId: fs.readFileSync(path.join(root, 'runtime/runtime-id.txt'), 'utf8'),
    manifest: JSON.parse(fs.readFileSync(path.join(root, 'release-manifest.json'), 'utf8')),
    preview: process.env.PREVIEW === 'true',
  });
}

module.exports = { publishedVersion, windowsPackagePlan, readWindowsPackagePlan };
if (require.main === module) console.log(JSON.stringify(readWindowsPackagePlan()));
