'use strict';

const { ID, VERSION, MAX_BYTES, sha, fail, decode } = require('./stickerPacks');

const ROOT = 'https://raw.githubusercontent.com/Muzi0336/WG-plugins/main/';
async function download(relative, limit) {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 30000);
  try {
    const response = await fetch(ROOT + relative, { redirect: 'error', signal: controller.signal });
    if (!response.ok) fail('获取表情包市场数据失败，HTTP ' + response.status, 502);
    const chunks = [];
    let size = 0;
    for await (const chunk of response.body) {
      size += chunk.length;
      if (size > limit) fail('市场文件超出大小限制', 413);
      chunks.push(chunk);
    }
    return Buffer.concat(chunks);
  } catch (err) {
    if (err.statusCode) throw err;
    fail('无法连接表情包市场，请稍后重试或从本地导入', 502);
  } finally {
    clearTimeout(timeout);
    controller.abort();
  }
}

async function catalog() {
  const bytes = await download('index-stickers.json', 8 * 1024 * 1024);
  let value;
  try { value = JSON.parse(bytes.toString('utf8')); } catch { fail('无法解析表情包目录', 502); }
  if (value?.format !== 'whale-sticker-catalog/1' || !Array.isArray(value.items)) fail('不支持的市场目录格式', 502);
  const ids = new Set();
  for (const item of value.items) {
    const pkg = item?.package;
    if (!item || typeof item.id !== 'string' || !ID.test(item.id) || ids.has(item.id)
      || typeof item.version !== 'string' || !VERSION.test(item.version)
      || pkg?.path !== 'sticker-packs/' + item.id + '-' + item.version + '.zip'
      || !Number.isSafeInteger(pkg.bytes) || pkg.bytes < 1 || pkg.bytes > MAX_BYTES
      || typeof pkg.sha256 !== 'string' || !/^[a-f0-9]{64}$/.test(pkg.sha256)
      || !Number.isInteger(item.imageCount) || item.imageCount < 1 || item.imageCount > 200
      || ['author', 'name', 'category', 'license'].some(k => typeof item[k] !== 'string' || !item[k].trim())) {
      fail('市场目录条目无效', 502);
    }
    ids.add(item.id);
  }
  return value.items;
}

// One short-lived download can be reused only after rechecking the current catalog.
let preview;
async function fromMarket(id, version, check, expectedHash) {
  const item = (await catalog()).find(row => row.id === id && row.version === version);
  if (!item) fail('市场版本已变化，请刷新后重试', 409);
  check();
  if (expectedHash && expectedHash !== item.package.sha256) fail('包内容已变化，请重新预览', 409);
  const data = preview && preview.until > Date.now() && preview.hash === item.package.sha256
    ? preview.data : await download(item.package.path, item.package.bytes);
  check();
  if (data.length !== item.package.bytes || sha(data) !== item.package.sha256) fail('市场资源包完整性校验失败', 409);
  const pack = decode(data);
  for (const key of ['id', 'version', 'name', 'author', 'category', 'license', 'imageCount', 'description', 'vectorVersion', 'dictionaryVersion']) {
    if (pack.manifest[key] !== item[key]) fail('下载内容与目录不一致，请刷新', 409);
  }
  preview = { hash: item.package.sha256, data, until: Date.now() + 120000 };
  return { data, pack };
}

module.exports = { catalog, fromMarket };
