'use strict';

const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const stickers = require('../src/adapters/stickers');

const DEFAULT_ROOT = path.resolve(__dirname, '..', 'assets', 'stickers');
const INPUT_IMAGE_NAME_RE = /^[^\\/:*?"<>|\x00-\x1f]+\.(?:png|gif|jpe?g|webp)$/i;
const IMAGE_NAME_RE = /^whale-[a-f0-9]{16}\.(?:png|gif|jpe?g|webp)$/;
const CATEGORY_ORDER = Object.freeze(Object.values(stickers.EMOTIONS));

function expectedType(file) {
  const ext = path.extname(file).toLowerCase();
  return ext === '.jpeg' ? '.jpg' : ext;
}

function readPresetFiles(root = DEFAULT_ROOT) {
  const base = path.resolve(root);
  const files = [];
  for (const category of CATEGORY_ORDER) {
    const directory = path.join(base, category);
    if (!fs.existsSync(directory) || !fs.lstatSync(directory).isDirectory()) {
      throw new Error('缺少内置表情分类目录：' + category);
    }
    for (const entry of fs.readdirSync(directory, { withFileTypes: true })) {
      if (entry.isDirectory()) continue;
      if (!entry.isFile() || !INPUT_IMAGE_NAME_RE.test(entry.name)) {
        throw new Error(`内置表情文件名无效：${category}/${entry.name}`);
      }
      const file = `${category}/${entry.name}`;
      if (!IMAGE_NAME_RE.test(entry.name)) {
        throw new Error(`内置表情文件名未统一：${file}，请运行 npm run stickers`);
      }
      const full = path.join(directory, entry.name);
      const bytes = fs.readFileSync(full);
      const type = stickers.imageType(bytes);
      if (!type || type !== expectedType(entry.name)) {
        throw new Error(`内置表情格式无效或文件已损坏：${file}`);
      }
      files.push({
        file,
        sha256: crypto.createHash('sha256').update(bytes).digest('hex'),
        bytes: bytes.length,
      });
    }
  }
  files.sort((a, b) => {
    const byCategory = CATEGORY_ORDER.indexOf(a.file.split('/')[0])
      - CATEGORY_ORDER.indexOf(b.file.split('/')[0]);
    return byCategory || a.file.localeCompare(b.file, 'zh-CN');
  });
  if (!files.length) throw new Error('内置表情目录里没有图片');
  if (files.length > 500) throw new Error('内置表情数量超过 500 张');
  return files;
}

function normalizePresetNames(root = DEFAULT_ROOT) {
  const base = path.resolve(root);
  let renamed = 0;
  let deduplicated = 0;
  for (const category of CATEGORY_ORDER) {
    const directory = path.join(base, category);
    if (!fs.existsSync(directory) || !fs.lstatSync(directory).isDirectory()) {
      throw new Error('缺少内置表情分类目录：' + category);
    }
    const entries = fs.readdirSync(directory, { withFileTypes: true })
      .filter((entry) => entry.isFile() && INPUT_IMAGE_NAME_RE.test(entry.name));
    for (const entry of entries) {
      const source = path.join(directory, entry.name);
      const bytes = fs.readFileSync(source);
      const type = stickers.imageType(bytes);
      if (!type || type !== expectedType(entry.name)) {
        throw new Error(`内置表情格式无效或文件已损坏：${category}/${entry.name}`);
      }
      const digest = crypto.createHash('sha256').update(bytes).digest('hex');
      const target = path.join(directory, `whale-${digest.slice(0, 16)}${type}`);
      if (source.toLowerCase() === target.toLowerCase()) {
        if (source !== target) fs.renameSync(source, target);
        continue;
      }
      if (fs.existsSync(target)) {
        if (!fs.readFileSync(target).equals(bytes)) {
          throw new Error(`内置表情短哈希冲突：${category}/${entry.name}`);
        }
        fs.unlinkSync(source);
        deduplicated++;
        continue;
      }
      fs.renameSync(source, target);
      renamed++;
    }
  }
  return { renamed, deduplicated };
}

function manifestFromFiles(files) {
  return {
    version: 1,
    files: files.map(({ file, sha256 }) => ({ file, sha256 })),
  };
}

function writePresetManifest(root = DEFAULT_ROOT) {
  const normalized = normalizePresetNames(root);
  const files = readPresetFiles(root);
  const manifest = manifestFromFiles(files);
  const manifestFile = path.join(path.resolve(root), 'manifest.json');
  fs.writeFileSync(manifestFile, JSON.stringify(manifest, null, 2) + '\n');
  return { manifest, files, manifestFile, ...normalized };
}

function verifyPresetCatalog(root = DEFAULT_ROOT) {
  const base = path.resolve(root);
  const files = readPresetFiles(base);
  const manifestFile = path.join(base, 'manifest.json');
  if (!fs.existsSync(manifestFile)) throw new Error('缺少内置表情清单 manifest.json');
  const manifest = JSON.parse(fs.readFileSync(manifestFile, 'utf8'));
  if (manifest?.version !== 1 || !Array.isArray(manifest.files)) {
    throw new Error('内置表情清单格式无效');
  }
  if (manifest.files.length !== files.length) {
    throw new Error(`内置表情清单数量不一致：清单 ${manifest.files.length}，目录 ${files.length}`);
  }
  const actual = new Map(files.map((item) => [item.file, item.sha256]));
  const listed = new Set();
  for (const item of manifest.files) {
    if (!item || typeof item.file !== 'string' || !actual.has(item.file)) {
      throw new Error('内置表情清单包含不存在或无效的文件：' + String(item?.file || ''));
    }
    if (listed.has(item.file)) throw new Error('内置表情清单包含重复文件：' + item.file);
    listed.add(item.file);
    if (item.sha256 !== actual.get(item.file)) {
      throw new Error('内置表情清单哈希不一致：' + item.file);
    }
  }
  return { manifest, files, manifestFile };
}

if (require.main === module) {
  try {
    const write = process.argv.includes('--write');
    const result = write ? writePresetManifest() : verifyPresetCatalog();
    const counts = {};
    for (const item of result.files) {
      const category = item.file.split('/')[0];
      counts[category] = (counts[category] || 0) + 1;
    }
    const summary = Object.entries(counts).map(([name, count]) => `${name} ${count}`).join('，');
    const changes = write ? `；重命名 ${result.renamed} 张，去重 ${result.deduplicated} 张` : '';
    console.log(`${write ? '已生成' : '已验证'} ${result.files.length} 张内置表情：${summary}${changes}`);
  } catch (error) {
    console.error(error.message);
    process.exitCode = 1;
  }
}

module.exports = {
  CATEGORY_ORDER,
  DEFAULT_ROOT,
  IMAGE_NAME_RE,
  INPUT_IMAGE_NAME_RE,
  manifestFromFiles,
  normalizePresetNames,
  readPresetFiles,
  verifyPresetCatalog,
  writePresetManifest,
};
