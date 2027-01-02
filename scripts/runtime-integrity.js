'use strict';

// 运行库随 Git 分发，逐文件校验可在缺文件、换行被改写时于打包前停止。
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');

const ignored = new Set(['wheelhouse', 'dotnet', 'vb-cable', '.built', '.temp', '.uv-cache', '__pycache__']);
const inventoryName = 'files.sha256.json';
const idName = 'runtime-id.txt';
const sha256 = data => crypto.createHash('sha256').update(data).digest('hex');

function inventory(root, relative = '') {
  const files = {};
  for (const entry of fs.readdirSync(path.join(root, relative), { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name, 'en'))) {
    const rel = relative ? `${relative}/${entry.name}` : entry.name;
    if (ignored.has(entry.name) || rel === inventoryName || rel === 'python/Scripts' || /\.py[co]$/.test(entry.name)) continue;
    if (entry.isSymbolicLink()) throw new Error(`运行库不允许符号链接：${rel}`);
    if (entry.isDirectory()) Object.assign(files, inventory(root, rel));
    else if (entry.isFile()) files[rel] = sha256(fs.readFileSync(path.join(root, rel)));
  }
  return files;
}

function runtimeId(root, actual) {
  for (const rel of ['node.exe', 'python/python.exe', 'python/python312.zip', 'ffmpeg/bin/ffmpeg.exe', 'manifest.json']) {
    if (!actual[rel]) throw new Error(`运行库缺少必要文件：${rel}`);
  }
  const manifest = JSON.parse(fs.readFileSync(path.join(root, 'manifest.json'), 'utf8'));
  for (const [component, rel] of [['node', 'node.exe'], ['python', 'python/python.exe'], ['ffmpeg', 'ffmpeg/bin/ffmpeg.exe']]) {
    if (manifest[component]?.sha256 !== actual[rel]) throw new Error(`运行库版本清单不匹配：${component}`);
  }
  // 只按核心版本匹配精简包。完整性仍由 verify 逐文件核对。
  const versions = ['node', 'python', 'ffmpeg'].map(key => {
    const version = manifest[key].version;
    if (typeof version !== 'string' || !version.trim()) throw new Error('缺少运行库版本：' + key);
    return version;
  });
  // 保留 Windows 4.10.0 已安装的标识，避免切换算法时强制下载完整包。
  if (JSON.stringify(versions) === '["v24.24.0","3.12.10","9.1"]') {
    return '37e432ae77fdb4714d13d1ad468b94f1a1d65bd723daf39e4987de47538acef4';
  }
  return sha256(JSON.stringify(versions));
}

function writeInventory(root) {
  const files = inventory(root);
  const id = runtimeId(root, files);
  fs.writeFileSync(path.join(root, idName), id);
  files[idName] = sha256(id);
  fs.writeFileSync(path.join(root, inventoryName), JSON.stringify(files, null, 2) + '\n');
}

function verify(root) {
  const expected = JSON.parse(fs.readFileSync(path.join(root, inventoryName), 'utf8'));
  const actual = inventory(root);
  for (const rel of new Set([...Object.keys(expected), ...Object.keys(actual)])) {
    if (!actual[rel]) throw new Error(`运行库缺少文件：${rel}`);
    if (!expected[rel]) throw new Error(`运行库存在未登记文件：${rel}`);
    if (actual[rel] !== expected[rel]) throw new Error(`运行库文件校验失败：${rel}`);
  }
  if (actual[idName] !== sha256(runtimeId(root, actual))) {
    throw new Error('运行库标识与实际文件不匹配，请运行 node scripts/runtime-integrity.js --write');
  }
  return Object.keys(actual).length;
}

if (require.main === module) {
  try {
    const root = path.resolve(__dirname, '../runtime');
    if (process.argv.includes('--write')) writeInventory(root);
    console.log(`仓库运行库校验通过：${verify(root)} 个文件`);
  } catch (error) {
    console.error(error.message);
    process.exitCode = 1;
  }
}

module.exports = { inventory, verify, writeInventory };
