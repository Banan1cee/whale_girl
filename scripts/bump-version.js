'use strict';

/**
 * 新开版本时，把「改版本号 + 写 CHANGELOG」合成一条命令。
 *
 * 用法：
 *   node scripts/bump-version.js "修好了 XXX"              # 补丁号 +1（默认）
 *   node scripts/bump-version.js "新增 XXX" --level=minor  # 次版本（只给新功能）
 *   node scripts/bump-version.js "紧急修 XXX" --level=hotfix # 第四位热修
 *   node scripts/bump-version.js "重构 XXX" --level=major  # 主版本
 *   npm run bump -- "修好了 XXX"
 *
 * 它会：
 *   1. 同步 package.json 和 Flutter 版本
 *   2. 在 docs/CHANGELOG.md 最上面插一条对应版本（内容就是你给的说明）
 *   3. 按正式清单核对中间版本的状态
 *
 * 已经存在同名版本会直接报错退出，避免同一个版本号改两次。
 */
const fs = require('node:fs');
const path = require('node:path');
const { bumpVersion } = require('./version-policy');

const { syncStatus, publishedVersion } = require('./release-notes');
const root = path.resolve(__dirname, '..');
const argv = process.argv.slice(2);
const levelArg = argv.find((a) => a.startsWith('--level='));
const level = levelArg ? levelArg.split('=')[1] : 'patch';
const desc = argv.filter((a) => !a.startsWith('--')).join(' ').trim();

if (!desc) {
  console.error('用法：node scripts/bump-version.js "这次改了什么" [--level=patch|minor|hotfix|major]');
  process.exit(1);
}
if (!['patch', 'minor', 'hotfix', 'major'].includes(level)) {
  console.error('--level 只能是 patch / minor / hotfix / major');
  process.exit(1);
}

const pkgPath = path.join(root, 'package.json');
const clPath = path.join(root, 'docs', 'CHANGELOG.md');
const pkg = JSON.parse(fs.readFileSync(pkgPath, 'utf8'));
let next;
try { next = bumpVersion(pkg.version, level); }
catch (error) { console.error(error.message); process.exit(1); }

let cl = fs.readFileSync(clPath, 'utf8');
// 版本号要放进正则：不只转义点，反斜杠和所有正则元字符都要转义，
// 否则特殊字符会被当成语法而不是字面量。
const escaped = String(next).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
const dupRe = new RegExp('^##\\s*' + escaped + '\\b', 'm');
if (dupRe.test(cl)) {
  console.error(`CHANGELOG 里已经有 ${next} 了：一个版本号只能对应一次改动，先确认再改。`);
  process.exit(1);
}

const category = ['minor', 'major'].includes(level) ? '新增' : '修复';
const entry = '## ' + next + '\n\n### ' + category + '\n\n- ' + desc + '\n\n';
const idx = cl.search(/^## /m);
cl = idx >= 0 ? cl.slice(0, idx) + entry + cl.slice(idx) : cl.trimEnd() + '\n\n' + entry;
const manifest = JSON.parse(fs.readFileSync(path.join(root, 'release-manifest.json'), 'utf8'));
cl = syncStatus(cl, publishedVersion(manifest));

const dartPath = path.join(root, 'launcher_flutter', 'pubspec.yaml');
const dart = fs.readFileSync(dartPath, 'utf8');
const dartVersion = (value) => value.replace(/^(\d+\.\d+\.\d+)\.(\d+)$/, '$1+$2');
if (dart.match(/^version:[ \t]*(\S+)[ \t]*$/m)?.[1] !== dartVersion(pkg.version)) {
  throw new Error('请先核对 Flutter 与 package.json 版本');
}

const old = pkg.version;
pkg.version = next;
fs.writeFileSync(dartPath, dart.replace(/^version:[^\r\n]+/m, 'version: ' + dartVersion(next)), 'utf8');
fs.writeFileSync(clPath, cl, 'utf8');
fs.writeFileSync(pkgPath, JSON.stringify(pkg, null, 4) + '\n', 'utf8');

console.log('版本 ' + old + ' → ' + next + '（' + level + '）');
console.log('请核对 CHANGELOG 分类和相关文档，运行 node scripts/release-check.js 并预览发布说明。');
