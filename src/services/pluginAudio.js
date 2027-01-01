'use strict';

const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { fetchMedia } = require('./publicMedia');
const { pluginDataPath } = require('./pluginDataPath');

const MAX_BYTES = 12 * 1024 * 1024;
const OUTBOX = 'plugin-audio-outbox';
const AUDIO_ID = /^[a-f0-9]{32}$/;
const failure = code => Object.assign(new Error(code), { code });

// 对齐桥接本地语音通道。只保留标准 PCM 头和采样，不把附加块传给播放器。
function pcmWave(bytes) {
  const invalid = () => { throw failure('invalid_audio'); };
  if (bytes.length < 44 || bytes.toString('latin1', 0, 4) !== 'RIFF'
    || bytes.toString('latin1', 8, 12) !== 'WAVE' || bytes.readUInt32LE(4) !== bytes.length - 8) invalid();
  let fmt, samples;
  for (let at = 12; at < bytes.length;) {
    if (at + 8 > bytes.length) invalid();
    const tag = bytes.toString('latin1', at, at + 4);
    const size = bytes.readUInt32LE(at + 4);
    const start = at + 8;
    at = start + size + (size & 1);
    if (at > bytes.length) invalid();
    if (tag === 'fmt ') {
      if (fmt || size < 16) invalid();
      fmt = bytes.subarray(start, start + 16);
    } else if (tag === 'data') {
      if (!fmt || samples) invalid();
      samples = bytes.subarray(start, start + size);
    }
  }
  if (!fmt || !samples) invalid();
  const channels = fmt.readUInt16LE(2);
  const rate = fmt.readUInt32LE(4);
  const frame = channels * 2;
  if (fmt.readUInt16LE(0) !== 1 || ![1, 2].includes(channels) || rate < 8000 || rate > 48000
    || fmt.readUInt16LE(14) !== 16 || fmt.readUInt16LE(12) !== frame || fmt.readUInt32LE(8) !== rate * frame
    || samples.length % frame || samples.length < rate * frame || samples.length > 55 * rate * frame) invalid();
  const header = Buffer.alloc(44);
  header.write('RIFF'); header.writeUInt32LE(samples.length + 36, 4);
  header.write('WAVEfmt ', 8); header.writeUInt32LE(16, 16);
  fmt.copy(header, 20);
  header.write('data', 36); header.writeUInt32LE(samples.length, 40);
  return Buffer.concat([header, samples]);
}

function localWave(file, plugin) {
  if (!file || file.includes('\0') || /^[\\/]{2}/.test(file) || path.extname(file).toLowerCase() !== '.wav') {
    throw failure('invalid_host_capability_input');
  }
  const source = path.isAbsolute(file) ? file : pluginDataPath(plugin.pluginData, file, 'file');
  let fd;
  try {
    if (!fs.lstatSync(source).isFile()) throw failure('invalid_audio');
    fd = fs.openSync(source, fs.constants.O_RDONLY | (fs.constants.O_NOFOLLOW || 0));
    const info = fs.fstatSync(fd);
    if (!info.isFile() || info.size < 44) throw failure('invalid_audio');
    if (info.size > MAX_BYTES) throw failure('audio_too_large');
    const buf = Buffer.alloc(info.size);
    let offset = 0;
    while (offset < buf.length) {
      const count = fs.readSync(fd, buf, offset, buf.length - offset, offset);
      if (!count) throw failure('invalid_audio');
      offset += count;
    }
    return buf;
  } catch (err) {
    if (err.code === 'audio_too_large') throw err;
    throw failure('invalid_audio');
  } finally {
    if (fd !== undefined) fs.closeSync(fd);
  }
}

async function getWave(input, plugin, options) {
  if (Boolean(input.url) === Boolean(input.file)) throw failure('invalid_host_capability_input');
  if (input.file) return pcmWave(localWave(input.file, plugin));
  const { body } = await fetchMedia(input.url, {
    ...options, kind: 'audio', maxBytes: MAX_BYTES,
    types: ['audio/wav', 'audio/x-wav', 'audio/wave', 'audio/vnd.wave', 'application/octet-stream'],
  });
  return pcmWave(body);
}

function outbox(config) {
  const base = config.paths?.dataDir;
  if (!base || !path.isAbsolute(base)) throw failure('audio_storage_failed');
  const dir = path.join(base, OUTBOX);
  if (!fs.existsSync(dir)) fs.mkdirSync(dir, { mode: 0o700 });
  if (!fs.lstatSync(dir).isDirectory()) throw failure('audio_storage_failed');
  return dir;
}

function stageWave(config, body) {
  const audioId = crypto.randomUUID().replaceAll('-', '');
  const audioSha256 = crypto.createHash('sha256').update(body).digest('hex');
  let fd, file;
  try {
    file = path.join(outbox(config), audioId + '.wav');
    fd = fs.openSync(file, 'wx', 0o600);
    fs.writeFileSync(fd, body);
    return { audioId, audioSha256, audioSize: body.length };
  } catch {
    if (fd !== undefined) {
      fs.closeSync(fd);
      fd = undefined;
      discardWave(config, audioId);
    }
    throw failure('audio_storage_failed');
  } finally {
    if (fd !== undefined) fs.closeSync(fd);
  }
}

function discardWave(config, audioId) {
  if (typeof audioId !== 'string' || !AUDIO_ID.test(audioId)) return;
  try { fs.unlinkSync(path.join(outbox(config), audioId + '.wav')); }
  catch { /* 任务已终止，清理失败不能导致重复发送。 */ }
}

module.exports = { getWave, stageWave, discardWave, AUDIO_ID, MAX_BYTES };
