'use strict';

const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');

const dns = require('node:dns');
const https = require('node:https');
const net = require('node:net');

const HOST = 'api.gengwiki.com';
const MAX_BYTES = 1024 * 1024;
const MAX_SIDE = 500;
const TIMEOUT_MS = 10000;
const reserved = new net.BlockList();
for (const [ip, bits] of [
  ['0.0.0.0', 8], ['10.0.0.0', 8], ['100.64.0.0', 10], ['127.0.0.0', 8],
  ['169.254.0.0', 16], ['172.16.0.0', 12], ['192.0.0.0', 24], ['192.0.2.0', 24],
  ['192.88.99.0', 24], ['192.168.0.0', 16], ['198.18.0.0', 15], ['198.51.100.0', 24],
  ['203.0.113.0', 24], ['224.0.0.0', 3],
]) reserved.addSubnet(ip, bits);
reserved.addSubnet('2001::', 23, 'ipv6');
reserved.addSubnet('2001:db8::', 32, 'ipv6');
reserved.addSubnet('2002::', 16, 'ipv6');
reserved.addSubnet('3fff::', 20, 'ipv6');

function publicAddress(ip) {
  if (net.isIPv4(ip)) return !reserved.check(ip);
  return net.isIPv6(ip) && /^[23][0-9a-f]{3}:/i.test(ip) && !reserved.check(ip, 'ipv6');
}

// 将校验过的地址直接交给本次 TLS 连接，避免校验后再次解析域名。
function publicLookup(host, options, callback) {
  dns.lookup(host, { all: true }, (error, addresses) => {
    if (error) return callback(fail('image_download_failed', 502));
    const allowed = addresses.filter(({ address }) => publicAddress(address));
    if (!allowed.length) return callback(fail('invalid_image_url'));
    if (options.all) return callback(null, allowed);
    callback(null, allowed[0].address, allowed[0].family);
  });
}

function download(url, { signal }) {
  return new Promise((resolve, reject) => {
    https.get(url, { signal, agent: false, lookup: publicLookup }, res => {
      resolve({
        status: res.statusCode,
        headers: { get: key => res.headers[key] },
        body: res,
      });
    }).on('error', reject);
  });
}

function fail(code, statusCode = 400) {
  return Object.assign(new Error(code), { code, statusCode });
}

function stickerUrl(value) {
  let url;
  try { url = new URL(String(value || '')); } catch { throw fail('invalid_image_url'); }
  const host = url.hostname.replace(/^\[|\]$|\.$/g, '');
  if (url.protocol !== 'https:' || !host || url.port || url.username || url.password
    || /(^|\.)(localhost|local)$/i.test(host)
    || (net.isIP(host) && !publicAddress(host))) throw fail('invalid_image_url');
  url.hash = '';
  return url;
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

async function fetchImage(value, { fetchImpl = download, signal, timeoutMs = TIMEOUT_MS } = {}) {
  const url = stickerUrl(value);
  if (typeof fetchImpl !== 'function') throw fail('image_download_failed', 503);
  const controller = new AbortController();
  let timedOut = false;
  const abort = () => controller.abort();
  signal?.addEventListener('abort', abort, { once: true });
  if (signal?.aborted) abort();
  const timer = setTimeout(() => { timedOut = true; controller.abort(); }, timeoutMs);
  try {
    const response = await fetchImpl(url.href, { method: 'GET', redirect: 'manual', signal: controller.signal });
    if (response.status >= 300 && response.status < 400) throw fail('image_redirect_blocked');
    if (response.status < 200 || response.status >= 300) throw fail('image_download_failed', response.status === 429 ? 429 : 502);
    const type = String(response.headers.get('content-type') || '').split(';')[0].trim().toLowerCase();
    if (!['image/png', 'image/jpeg', 'image/gif', 'image/webp'].includes(type)) throw fail('invalid_image');
    if (Number(response.headers.get('content-length')) > MAX_BYTES) throw fail('image_too_large', 413);
    if (!response.body) throw fail('invalid_image');
    const chunks = [];
    let bytes = 0;
    for await (const chunk of response.body) {
      bytes += chunk.byteLength;
      if (bytes > MAX_BYTES) throw fail('image_too_large', 413);
      chunks.push(Buffer.from(chunk));
    }
    const body = Buffer.concat(chunks);
    return { folder: url.hostname === HOST ? '梗Wiki' : '.plugin-outbox', body, ...validateImage(body) };
  } catch (err) {
    if (controller.signal.aborted) throw fail(timedOut ? 'image_timeout' : 'image_download_aborted', timedOut ? 504 : 499);
    if (err?.statusCode) throw err;
    throw fail('image_download_failed', 502);
  } finally {
    clearTimeout(timer);
    controller.abort();
    signal?.removeEventListener('abort', abort);
  }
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
