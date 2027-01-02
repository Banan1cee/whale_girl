'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { versionMetadata } = require('./version-policy');

const ROOT = path.resolve(__dirname, '..');
const PLATFORMS = {
  android: { prefix: 'android-v', file: 'scripts/versions/android.json' },
  macos: { prefix: 'macos-v', file: 'scripts/versions/macos.json' },
  docker: { prefix: 'docker-v', file: 'scripts/versions/docker.json' },
  linux: { prefix: 'linux-v', file: 'scripts/versions/linux.json' },
  windows: { prefix: 'windows-v', file: 'package.json' },
};

function source(platform, root = ROOT) {
  const item = PLATFORMS[platform];
  if (!Object.hasOwn(PLATFORMS, platform)) throw new Error(`未知平台：${platform}`);
  const pkg = JSON.parse(fs.readFileSync(path.join(root, item.file), 'utf8').replace(/^\uFEFF/, ''));
  return { ...item, platform, packageFile: item.file, rawVersion: String(pkg.version || '').trim() };
}

function resolvePlatform(platform, { tag } = {}, root = ROOT) {
  const item = source(platform, root);
  if (tag !== undefined) {
    const text = String(tag || '').trim();
    if (!text.startsWith(item.prefix)) throw new Error(`${platform} 版本 tag 必须以 ${item.prefix} 开头`);
    if (text !== item.prefix + item.rawVersion) throw new Error('tag版本与package版本不一致');
    const parsed = versionMetadata(item.rawVersion, { tag: text.slice(item.prefix.length) });
    return { ...item, ...parsed, tag: text };
  }
  return { ...item, ...versionMetadata(item.rawVersion) };
}

function main(argv) {
  const [platform, ...args] = argv;
  if (args[0] === '--stage' && args.length === 2) {
    const pkg = JSON.parse(fs.readFileSync(args[1], 'utf8'));
    // Linux 更新按独立版本判断，插件与网页主题则按同包内核的能力判断。
    if (platform === 'linux') pkg.coreVersion = resolvePlatform('windows').version;
    pkg.platform = platform;
    pkg.version = resolvePlatform(platform).version;
    pkg.updateEpoch = 0;
    fs.writeFileSync(args[1], JSON.stringify(pkg, null, 2) + '\n');
    return;
  }
  let tag;
  if (args.length) {
    if (args.length !== 2 || args[0] !== '--tag') throw new Error('用法：platform-version.js <platform> [--tag tag]');
    tag = args[1];
  }
  console.log(JSON.stringify(resolvePlatform(platform, { tag })));
}

module.exports = { PLATFORMS, resolvePlatform, source };
if (require.main === module) {
  try { main(process.argv.slice(2)); }
  catch (error) { console.error(error.message); process.exitCode = 1; }
}
