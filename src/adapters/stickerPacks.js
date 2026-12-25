'use strict';

const path = require('node:path');
const fs = require('node:fs');
const crypto = require('node:crypto');
const stickers = require('./stickers');
const { replaceFileAtomicSync } = require('../infra/atomicFile');

const { PACK_ID_RE: ID, PACK_VERSION_RE: VERSION, MAX_PACKAGE_BYTES: MAX_BYTES, decodePack } = require('./stickerPackArchive');
const sha = data => crypto.createHash('sha256').update(data).digest('hex');
function fail(message, statusCode = 400) {
  throw Object.assign(new Error(message), { statusCode });
}

function newer(a, b) {
  const other = b.split('.');
  for (const [i, n] of a.split('.').entries()) {
    const diff = Number(n) - Number(other[i]);
    if (diff) return diff > 0;
  }
  return false;
}

function decode(data) {
  if (!data.length || data.length > MAX_BYTES) fail('表情包大小应在 16 MiB 以内');
  try {
    return decodePack(data);
  } catch (err) {
    fail('无法读取表情包，请检查 ZIP 和图片标注。' + String(err.message).slice(0, 100));
  }
}

function brief(manifest) {
  const { files, ...info } = manifest;
  return { ...info, animatedCount: files.filter(f => f.file.endsWith('.gif')).length };
}

// Keep the validated ZIP as the single installed artifact. Only the most recently
// viewed pack retains image bytes. The searchable rows contain no binary data.
class StickerPacks {
  constructor(dataDir, readOnly) {
    this.dir = path.join(dataDir, 'sticker-packs');
    this.readOnly = readOnly;
    this.entries = new Map();
    this.revision = 0;
    this.last = null;
    this.loaded = false;
  }

  file(id) {
    if (typeof id !== 'string' || !ID.test(id)) fail('无效的表情包编号');
    return path.join(this.dir, id + '.zip');
  }

  _read(id) {
    const file = this.file(id);
    if (!stickers.regularFile(file, this.dir) || fs.statSync(file).size > MAX_BYTES) fail('资源包已被移动或损坏', 409);
    return fs.readFileSync(file);
  }

  _entry(pack, digest, enabled) {
    const { manifest, rows } = pack;
    const emotion = 'pack:' + manifest.id;
    return {
      info: { ...brief(manifest), enabled }, digest,
      rows: rows.map(({ hash, file, metadata, vector }) => ({
        id: emotion + '/' + file, emotion, label: manifest.category,
        name: path.basename(file), packId: manifest.id, hash, metadata: { ...metadata, source: 'pack' }, vector,
      })),
    };
  }

  *_scan(force) {
    if (this.loaded && !force) return;
    const before = this.revision;
    const next = new Map();
    let names = [];
    try {
      if (!fs.lstatSync(this.dir).isSymbolicLink()) names = fs.readdirSync(this.dir).sort();
    } catch (err) {
      if (err.code !== 'ENOENT') throw err;
    }
    for (const name of names) {
      if (!name.endsWith('.zip')) continue;
      const id = name.slice(0, -4);
      if (!ID.test(id)) continue;
      if (next.size) yield;
      if (before !== this.revision) return;
      try {
        const data = this._read(id);
        const pack = decode(data);
        if (pack.manifest.id !== id) fail('包的文件名与清单不符');
        next.set(id, this._entry(pack, sha(data), !fs.existsSync(this.file(id) + '.disabled')));
      } catch {
        // Isolate damaged packages so the rest of the library stays available.
        next.set(id, { info: { id, name: id, version: '', enabled: false, damaged: true,
          imageCount: 0, animatedCount: 0 }, rows: [] });
      }
    }
    this.entries = next;
    this.last = null;
    this.loaded = true;
    this.revision++;
  }

  load(force = false) {
    const scan = this._scan(force);
    while (!scan.next().done) { /* Synchronous callers need a complete snapshot. */ }
  }

  async refresh(force) {
    const scan = this._scan(force);
    while (!scan.next().done) await new Promise(resolve => setImmediate(resolve));
  }

  list() {
    this.load();
    return Array.from(this.entries.values(), entry => ({ ...entry.info }));
  }

  _writable() {
    if (this.readOnly) fail('离线图库只读', 403);
    this.load();
    stickers.safeDirectory(this.dir);
  }

  install(data, pack, rebuild = false) {
    const { id, author, version } = pack.manifest;
    const file = this.file(id);
    this._writable();
    const old = this.entries.get(id);
    if (old) {
      if (old.info.damaged || sha(this._read(id)) !== old.digest) fail('已安装的包有变化，请重新扫描或卸载后再安装', 409);
      if (author !== old.info.author || (!rebuild && !newer(version, old.info.version))) {
        fail('请使用同一作者发布的更高版本', 409);
      }
    } else if (fs.existsSync(file)) fail('资源包文件已存在，请重新扫描', 409);
    const entry = this._entry(pack, sha(data), !fs.existsSync(file + '.disabled'));
    replaceFileAtomicSync(file, data);
    this.entries.set(id, entry);
    this.last = { id, pack, digest: entry.digest };
    this.revision++;
  }

  change(id, enabled) {
    this._writable();
    const file = this.file(id);
    const entry = this.entries.get(id);
    if (!entry) fail('未安装这个表情包', 404);
    const marker = file + '.disabled';
    if (enabled === null) {
      const stat = fs.lstatSync(file, { throwIfNoEntry: false });
      if (!stat?.isFile() || stat.isSymbolicLink()) fail('无法卸载这个文件，请检查资源目录', 409);
      fs.unlinkSync(file);
      this.entries.delete(id);
      this.last = null;
    } else {
      if (typeof enabled !== 'boolean' || entry.info.damaged) fail('无法切换表情包状态');
      if (!enabled) replaceFileAtomicSync(marker, 'disabled');
      entry.info.enabled = enabled;
    }
    if (enabled !== false && fs.existsSync(marker)) fs.unlinkSync(marker);
    this.revision++;
  }

  read(id, check = false) {
    this.load();
    const entry = this.entries.get(id);
    if (!entry || entry.info.damaged) fail('资源包不存在或已经损坏', 409);
    if (!check && this.last?.id === id && this.last.digest === entry.digest) return this.last.pack;
    const data = this._read(id);
    if (sha(data) !== entry.digest) fail('资源包已经变化，请重新扫描', 409);
    if (this.last?.id === id && this.last.digest === entry.digest) return this.last.pack;
    const pack = decode(data);
    this.last = { id, pack, digest: entry.digest };
    return pack;
  }

  bytes(row, check = false) {
    const pack = this.read(row.packId, check);
    const image = pack.rows.find(i => i.hash === row.hash && row.id === 'pack:' + row.packId + '/' + i.file);
    if (!image) fail('资源包图片已变化，请刷新', 409);
    return image.bytes;
  }

  stage(row, dir) {
    const bytes = this.bytes(row, true);
    const outbox = path.join(dir, '.pack-outbox');
    stickers.safeDirectory(outbox);
    const file = path.join(outbox, crypto.randomUUID() + path.extname(row.name));
    fs.writeFileSync(file, bytes, { flag: 'wx' });
    return file;
  }
}

module.exports = { StickerPacks, ID, VERSION, MAX_BYTES, brief, decode, fail, sha };
