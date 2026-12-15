'use strict';

const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { packageNames } = require('./platform-releases');
const { resolvePlatform } = require('./platform-version');
const { compareVersions } = require('./version-policy');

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

function report(platform, dir, previous = []) {
  const { version } = resolvePlatform(platform);
  const results = {};
  const sums = [];
  const lines = ['| 文件 | 体积 | 较上一版 | 节省 |', '|---|---:|---:|---:|'];
  for (const desktop of platform === 'linux' ? [false, true] : [false]) {
    const names = packageNames(platform, version, desktop);
    const full = describe(dir, names.full), slim = describe(dir, names.slim);
    if (slim.bytes >= full.bytes) throw new Error('精简包未减小 ' + slim.name);
    results[desktop ? 'linux-desktop' : platform] = { full, slim };
    for (const [kind, pkg] of Object.entries({ full, slim })) {
      sums.push(pkg.sha256 + '  ' + pkg.name);
      const old = previous.filter(r => !r.draft && !r.prerelease && r.tag_name?.startsWith(platform + '-v'))
        .map(r => ({ v: r.tag_name.slice(platform.length + 2), assets: r.assets }))
        .filter(r => /^\d{1,5}(\.\d{1,5}){1,3}$/.test(r.v) && compareVersions(r.v, version) < 0)
        .sort((a,b) => compareVersions(b.v, a.v))
        .map(r => r.assets?.find(a => a.name === packageNames(platform, r.v, desktop)[kind])).find(Boolean);
      const delta = old ? size(pkg.bytes - old.size) : '无历史附件';
      lines.push('| ' + pkg.name + ' | ' + size(pkg.bytes) + ' | ' + delta + ' | ' +
        (kind === 'slim' ? (100 - 100 * slim.bytes / full.bytes).toFixed(1) + '%' : '—') + ' |');
    }
    if (platform === 'windows' && full.bytes > 135 * 1048576) {
      lines.push('', '完整包超出 135 MiB 目标 ' + (full.bytes / 1048576 - 135).toFixed(2) + ' MiB。主要目录未压缩体积');
      for (const root of ['runtime/python', 'runtime/vb-cable', 'launcher_flutter/build/windows/x64/runner/Release', 'src', 'assets']) {
        if (!fs.existsSync(root)) continue;
        const total = fs.readdirSync(root, { recursive: true, withFileTypes: true })
          .filter(f => f.isFile()).reduce((sum,f) => sum + fs.statSync(path.join(f.parentPath, f.name)).size, 0);
        lines.push('- ' + root + ' ' + (total / 1048576).toFixed(1) + ' MiB');
      }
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
