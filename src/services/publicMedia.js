'use strict';

const dns = require('node:dns');
const https = require('node:https');
const net = require('node:net');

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
function publicLookup(kind, host, options, callback) {
  dns.lookup(host, { all: true }, (error, addresses) => {
    if (error) return callback(fail(`${kind}_download_failed`, 502));
    const allowed = addresses.filter(({ address }) => publicAddress(address));
    if (!allowed.length) return callback(fail(`invalid_${kind}_url`));
    if (options.all) return callback(null, allowed);
    callback(null, allowed[0].address, allowed[0].family);
  });
}

function download(url, { signal, kind }) {
  return new Promise((resolve, reject) => {
    https.get(url, { signal, agent: false, lookup: publicLookup.bind(null, kind) }, res => {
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

function mediaUrl(value, kind) {
  let url;
  try { url = new URL(String(value || '')); } catch { throw fail(`invalid_${kind}_url`); }
  const host = url.hostname.replace(/^\[|\]$|\.$/g, '');
  if (url.protocol !== 'https:' || !host || url.port || url.username || url.password
    || /(^|\.)(localhost|local)$/i.test(host)
    || (net.isIP(host) && !publicAddress(host))) throw fail(`invalid_${kind}_url`);
  url.hash = '';
  return url;
}

async function fetchMedia(value, { kind, types, maxBytes, fetchImpl = download, signal, timeoutMs = 10000 }) {
  const url = mediaUrl(value, kind);
  if (typeof fetchImpl !== 'function') throw fail(`${kind}_download_failed`, 503);
  const controller = new AbortController();
  let timedOut = false;
  const abort = () => controller.abort();
  signal?.addEventListener('abort', abort, { once: true });
  if (signal?.aborted) abort();
  const timer = setTimeout(() => { timedOut = true; controller.abort(); }, timeoutMs);
  try {
    const response = await fetchImpl(url.href, { method: 'GET', redirect: 'manual', signal: controller.signal, kind });
    if (response.status >= 300 && response.status < 400) throw fail(`${kind}_redirect_blocked`);
    if (response.status < 200 || response.status >= 300) throw fail(`${kind}_download_failed`, response.status === 429 ? 429 : 502);
    const type = String(response.headers.get('content-type') || '').split(';')[0].trim().toLowerCase();
    if (!types.includes(type)) throw fail(`invalid_${kind}`);
    if (Number(response.headers.get('content-length')) > maxBytes) throw fail(`${kind}_too_large`, 413);
    if (!response.body) throw fail(`invalid_${kind}`);
    const chunks = [];
    let bytes = 0;
    for await (const chunk of response.body) {
      bytes += chunk.byteLength;
      if (bytes > maxBytes) throw fail(`${kind}_too_large`, 413);
      chunks.push(Buffer.from(chunk));
    }
    return { hostname: url.hostname, body: Buffer.concat(chunks, bytes) };
  } catch (err) {
    if (controller.signal.aborted) throw fail(timedOut ? `${kind}_timeout` : `${kind}_download_aborted`, timedOut ? 504 : 499);
    if (err?.statusCode) throw err;
    throw fail(`${kind}_download_failed`, 502);
  } finally {
    clearTimeout(timer);
    controller.abort();
    signal?.removeEventListener('abort', abort);
  }
}

module.exports = { fetchMedia, mediaUrl };
