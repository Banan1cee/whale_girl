'use strict';

const path = require('node:path');
const fs = require('node:fs');
const stickers = require('../adapters/stickers');
const { forConfig } = require('../adapters/stickerIndex');
const { brief, fail, decode, MAX_BYTES, sha } = require('../adapters/stickerPacks');
const { catalog, fromMarket } = require('../adapters/stickerCatalog');

const { encodePack } = require('../adapters/stickerPackArchive');

function encode(info, rows) {
  try { return encodePack(info, rows); }
  catch (error) { fail('制作失败。' + String(error.message).slice(0, 100)); }
}

function local(data) {
  if (typeof data !== 'string' || !data || data.length > Math.ceil(MAX_BYTES / 3) * 4) fail('请选择 16 MiB 以内的 ZIP');
  const bytes = Buffer.from(data, 'base64');
  if (bytes.toString('base64') !== data) fail('ZIP 编码无效');
  return { data: bytes, pack: decode(bytes) };
}

function exportSelection(index, info) {
  if (!Array.isArray(info.items) || !info.items.length || info.items.length > 200) fail('每包请选择 1 到 200 张图片');
  const byId = new Map(index.items().map(row => [row.id, row]));
  const seen = new Set();
  let size = 0;
  const rows = [];
  for (const wanted of info.items) {
    const row = byId.get(wanted?.id);
    if (!row || row.emotion !== wanted.emotion || row.hash !== wanted.hash) fail('图片已变化或已停用，请刷新图库', 409);
    if (seen.has(row.hash)) continue;
    if (row.metadata.source === 'pending') fail('请先为所选图片补充含义');
    let bytes;
    if (row.packId) bytes = index.packs.bytes(row);
    else {
      const file = stickers.resolveImage(index.dir, row.emotion, row.id);
      if (!file || fs.statSync(file).size > 4 * 1024 * 1024) fail('图片已移除或超过 4 MiB');
      bytes = fs.readFileSync(file);
    }
    if (sha(bytes) !== row.hash) fail('图片内容已变化，请重新扫描', 409);
    size += bytes.length;
    if (size > 32 * 1024 * 1024) fail('图片总大小超过 32 MiB');
    rows.push({ bytes, metadata: row.metadata });
    seen.add(row.hash);
  }
  const { id, name, author, version, category, description = '', license } = info;
  const data = encode({ id, name, author, version, category, description, license }, rows);
  const { manifest } = decode(data);
  return { data: data.toString('base64'), filename: manifest.id + '-' + manifest.version + '.zip', manifest };
}

module.exports = async function packRequest(service, generation, action, body) {
  const config = service.config;
  function check() {
    service.requireEnabled();
    if (service.generation !== generation || service.closed) fail('表情包开关已变化，请刷新', 409);
  }
  check();
  const index = forConfig(config);
  const { packs } = index;
  if (action === 'catalog') {
    const items = await catalog();
    check();
    return { items };
  }
  if (action === 'list') return { items: packs.list() };
  if (action === 'export') return exportSelection(index, body);

  if (['install', 'uninstall'].includes(action) && body.confirm !== true) fail('请先确认安装或卸载', 403);
  let result = {};
  if (action === 'install' || action === 'preview') {
    const { data, pack } = Object.hasOwn(body, 'data') ? local(body.data) : await fromMarket(body.id, body.version, check, body.sha256);
    check();
    if (index !== forConfig(config)) fail('图库已变化，请刷新', 409);
    const { manifest, rows, rebuilt } = pack;
    result = { manifest, rebuilt, sha256: sha(data) };
    if (action === 'preview') {
      const images = rows.slice(0, 6).map(({ bytes, file, metadata }) => ({
        data: bytes.toString('base64'), mime: 'image/' + path.extname(file).slice(1).replace('jpg', 'jpeg'),
        summary: metadata.summary, meaning: metadata.meaning,
      }));
      return { ...result, images };
    }
    if (body.sha256 && result.sha256 !== body.sha256) fail('包内容已变化，请重新预览', 409);
    packs.install(data, pack);
  } else if (action === 'rebuild') {
    const current = packs.read(body.id, true);
    const data = encode(brief(current.manifest), current.rows);
    const pack = decode(data);
    packs.install(data, pack, true);
    result = { manifest: pack.manifest, rebuilt: pack.rows.length };
  } else if (action === 'enable') {
    if (typeof body.enabled !== 'boolean') fail('请指定是否启用');
    packs.change(body.id, body.enabled);
  } else if (action === 'uninstall') {
    packs.change(body.id, null);
  } else fail('未知表情包操作', 404);
  service.invalidateStatus();
  service.cancelPackJobs(result.manifest?.id || body.id);
  return result;
};
