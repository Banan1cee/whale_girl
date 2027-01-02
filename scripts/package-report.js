'use strict';

const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { packageNames } = require('./platform-releases');
const { resolvePlatform } = require('./platform-version');
const { compareVersions } = require('./version-policy');
const { readWindowsPackagePlan } = require('./windows-packages');

function size(bytes) {
  return Math.abs(bytes) < 1048576 ? (bytes / 1024).toFixed(2) + ' KiB' : (bytes / 1048576).toFixed(2) + ' MiB';
}

function describe(dir, name) {
  const file = path.join(dir, name);
  const bytes = fs.statSync(file).size;
  if (!bytes) throw new Error('空安装包 ' + name);
  const hash = crypto.createHash('sha256');
  const fd = fs.openSync(file, 'r');
  const buffer = Buffer.alloc(1024 * 1024);
  try {
    let count;
    while ((count = fs.readSync(fd, buffer)) > 0) hash.update(buffer.subarray(0, count));
  } finally { fs.closeSync(fd); }
  return { name, bytes, sha256: hash.digest('hex') };
}

function report(platform, dir, previous = [], plan) {
  const { version } = resolvePlatform(platform);
  const buildSlim = platform !== 'windows' || (plan ?? readWindowsPackagePlan()).buildSlim;
  const results = {};
  const sums = [];
  const lines = ['| 文件 | 体积 | 较上一版 | 节省 |', '|---|---:|---:|---:|'];
  for (const desktop of platform === 'linux' ? [false, true] : [false]) {
    const names = packageNames(platform, version, desktop);
    const packages = { full: describe(dir, names.full) };
    if (buildSlim) packages.slim = describe(dir, names.slim);
    if (platform === 'windows') {
      // 上传步骤收集目录内的 exe，不能把上次编译留下的精简包一同发布。
      const expected = new Set(Object.values(packages).map(pkg => pkg.name));
      const extra = fs.readdirSync(dir).find(name => /\.exe$/i.test(name) && !expected.has(name));
      if (extra) throw new Error('存在计划外的 Windows 安装包 ' + extra);
    }
    results[desktop ? 'linux-desktop' : platform] = packages;
    for (const [kind, pkg] of Object.entries(packages)) {
      sums.push(pkg.sha256 + '  ' + pkg.name);
      const old = previous.filter(r => !r.draft && !r.prerelease && r.tag_name?.startsWith(platform + '-v'))
        .map(r => ({ v: r.tag_name.slice(platform.length + 2), assets: r.assets }))
        .filter(r => /^\d{1,5}(\.\d{1,5}){1,3}$/.test(r.v) && compareVersions(r.v, version) < 0)
        .sort((a,b) => compareVersions(b.v, a.v))
        .map(r => r.assets?.find(a => a.name === packageNames(platform, r.v, desktop)[kind])).find(Boolean);
      const delta = old ? size(pkg.bytes - old.size) : '无历史附件';
      lines.push('| ' + pkg.name + ' | ' + size(pkg.bytes) + ' | ' + delta + ' | ' +
        (kind === 'slim' ? (100 - 100 * pkg.bytes / packages.full.bytes).toFixed(1) + '%' : '—') + ' |');
    }
  }
  fs.writeFileSync(path.join(dir, 'SHA256SUMS.txt'), sums.join('\n') + '\n');
  fs.writeFileSync(path.join(dir, 'packages.json'), JSON.stringify(results, null, 2) + '\n');
  const summary = lines.join('\n') + '\n';
  if (process.env.GITHUB_STEP_SUMMARY) fs.appendFileSync(process.env.GITHUB_STEP_SUMMARY, summary);
  console.log(summary);
  return results;
}

module.exports = { report };
if (require.main === module) {
  const [platform, dir, history] = process.argv.slice(2);
  report(platform, dir, history ? JSON.parse(fs.readFileSync(history, 'utf8').replace(/^\uFEFF/, '')).flat() : []);
}
