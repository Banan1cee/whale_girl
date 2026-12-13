'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { versionMetadata } = require('./version-policy');

const ROOT = path.resolve(__dirname, '..');
const PLATFORMS = {
  windows: { prefix: 'windows-v', file: 'package.json' },
};

function source(platform, root = ROOT) {
  const item = PLATFORMS[platform];
  if (!item) throw new Error(`未知平台：${platform}`);
  const pkg = JSON.parse(fs.readFileSync(path.join(root, item.file), 'utf8').replace(/^\uFEFF/, ''));
  return { ...item, platform, packageFile: item.file, rawVersion: String(pkg.version || '').trim() };
}

function resolvePlatform(platform, { tag } = {}, root = ROOT) {
  const item = source(platform, root);
  if (tag !== undefined) {
    const text = String(tag || '').trim();
    if (!text.startsWith(item.prefix)) throw new Error(`${platform} 版本 tag 必须以 ${item.prefix} 开头`);
    const parsed = versionMetadata(item.rawVersion, { tag: text.slice(item.prefix.length) });
    return { ...item, ...parsed, tag: text };
  }
  return { ...item, ...versionMetadata(item.rawVersion) };
}

function main(argv) {
  const [platform, ...args] = argv;
  let tag;
  if (args.length) {
    if (args.length !== 2 || args[0] !== '--tag') throw new Error('用法：platform-version.js windows [--tag tag]');
    tag = args[1];
  }
  console.log(JSON.stringify(resolvePlatform(platform, { tag })));
}

module.exports = { PLATFORMS, resolvePlatform, source };
if (require.main === module) {
  try { main(process.argv.slice(2)); }
  catch (error) { console.error(error.message); process.exitCode = 1; }
}
