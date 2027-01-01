'use strict';

const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');

const { fetchMedia, mediaUrl } = require('./publicMedia');

const HOST = 'api.gengwiki.com';
const MAX_BYTES = 1024 * 1024;
const MAX_SIDE = 500;

function fail(code, statusCode = 400) {
  return Object.assign(new Error(code), { code, statusCode });
}

function stickerUrl(value) {
  return mediaUrl(value, 'image');
}

function imageMeta(bytes) {
  if (!Buffer.isBuffer(bytes) || bytes.length < 10 || bytes.length > MAX_BYTES) throw fail('invalid_image');
  if (bytes.subarray(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])) && bytes.length >= 24) {
    return { ext: '.png', width: bytes.readUInt32BE(16), height: bytes.readUInt32BE(20) };
  }
  if ((bytes.toString('ascii', 0, 6) === 'GIF87a' || bytes.toString('ascii', 0, 6) === 'GIF89a') && bytes.length >= 10) {
    return { ext: '.gif', width: bytes.readUInt16LE(6), height: bytes.readUInt16LE(8) };
  }
  if (bytes[0] === 0xff && bytes[1] === 0xd8) {
    let at = 2;
    while (at + 9 < bytes.length) {
      if (bytes[at] !== 0xff) { at++; continue; }
      const marker = bytes[at + 1];
      if ([0xc0, 0xc1, 0xc2, 0xc3, 0xc5, 0xc6, 0xc7, 0xc9, 0xca, 0xcb, 0xcd, 0xce, 0xcf].includes(marker)) {
        return { ext: '.jpg', width: bytes.readUInt16BE(at + 7), height: bytes.readUInt16BE(at + 5) };
      }
      if (marker === 0xd8 || marker === 0xd9) { at += 2; continue; }
      const size = bytes.readUInt16BE(at + 2);
      if (size < 2) break;
      at += 2 + size;
    }
  }
  if (bytes.toString('ascii', 0, 4) === 'RIFF' && bytes.toString('ascii', 8, 12) === 'WEBP' && bytes.length >= 30) {
    const chunk = bytes.toString('ascii', 12, 16);
    if (chunk === 'VP8X') {
      return { ext: '.webp', width: 1 + bytes.readUIntLE(24, 3), height: 1 + bytes.readUIntLE(27, 3) };
    }
    if (chunk === 'VP8L' && bytes[20] === 0x2f) {
      const width = 1 + (((bytes[21] | bytes[22] << 8) & 0x3fff));
      const height = 1 + (((bytes[22] >> 6) | bytes[23] << 2 | bytes[24] << 10) & 0x3fff);
      return { ext: '.webp', width, height };
    }
    if (chunk === 'VP8 ' && bytes[23] === 0x9d && bytes[24] === 0x01 && bytes[25] === 0x2a) {
      return { ext: '.webp', width: bytes.readUInt16LE(26) & 0x3fff, height: bytes.readUInt16LE(28) & 0x3fff };
    }
  }
  throw fail('invalid_image');
}

function validateImage(bytes) {
  const meta = imageMeta(bytes);
  if (!meta.width || !meta.height || meta.width > MAX_SIDE || meta.height > MAX_SIDE) throw fail('image_dimensions_invalid');
  return { ...meta, sha256: crypto.createHash('sha256').update(bytes).digest('hex') };
}

async function fetchImage(value, { fetchImpl, signal, timeoutMs } = {}) {
  const { hostname, body } = await fetchMedia(value, {
    kind: 'image', types: ['image/png', 'image/jpeg', 'image/gif', 'image/webp'],
    maxBytes: MAX_BYTES, fetchImpl, signal, timeoutMs,
  });
  return { folder: hostname === HOST ? '梗Wiki' : '.plugin-outbox', body, ...validateImage(body) };
}

function saveImage(root, image) {
  if (!root || !path.isAbsolute(root)) throw fail('image_root_invalid', 500);
  const dir = path.join(root, image.folder === '.plugin-outbox' ? image.folder : '梗Wiki');
  fs.mkdirSync(dir, { recursive: true });
  const file = path.join(dir, image.sha256 + image.ext);
  if (!fs.existsSync(file)) {
    const tmp = file + '.' + process.pid + '.' + crypto.randomUUID() + '.tmp';
    fs.writeFileSync(tmp, image.body, { flag: 'wx', mode: 0o600 });
    try { fs.renameSync(tmp, file); } catch (err) {
      try { fs.unlinkSync(tmp); } catch { /* best effort */ }
      if (err.code !== 'EEXIST') throw err;
    }
  }
  const stat = fs.lstatSync(file);
  if (!stat.isFile() || stat.isSymbolicLink() || stat.size !== image.body.length
      || crypto.createHash('sha256').update(fs.readFileSync(file)).digest('hex') !== image.sha256) {
    throw fail('image_cache_invalid', 500);
  }
  return file;
}

module.exports = { HOST, MAX_BYTES, MAX_SIDE, stickerUrl, imageMeta, validateImage, fetchImage, saveImage };
