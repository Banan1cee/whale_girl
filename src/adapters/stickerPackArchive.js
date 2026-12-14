'use strict';

const crypto = require('node:crypto');
const zlib = require('node:zlib');
const { TextDecoder } = require('node:util');
const { VECTOR_VERSION, buildVector } = require('../core/stickerVectors');
const PACK_VERSION_RE = /^(?:0|[1-9]\d{0,8})\.(?:0|[1-9]\d{0,8})\.(?:0|[1-9]\d{0,8})$/;

const PACK_FORMAT = 'whale-sticker-pack/1';
const DICTIONARY_VERSION = 1;
const MAX_PACKAGE_BYTES = 16 * 1024 * 1024;
const MAX_UNCOMPRESSED_BYTES = 32 * 1024 * 1024;
const MAX_IMAGE_BYTES = 4 * 1024 * 1024;
const MAX_IMAGES = 200;
const MAX_MANIFEST_BYTES = 128 * 1024;
const MAX_SEMANTICS_BYTES = 2 * 1024 * 1024;
const MAX_VECTORS_BYTES = 4 * 1024 * 1024;

const MAX_FILES = MAX_IMAGES + 3;
const UTF8_DECODER = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true });

const PACK_ID_RE = /^[a-z][a-z0-9-]{0,47}(?![\s\S])/;
const HASH_RE = /^[a-f0-9]{64}(?![\s\S])/;
const IMAGE_FILE_RE = /^images\/[a-zA-Z0-9_-]{1,64}\.(png|jpg|gif|webp)(?![\s\S])/;
const SAFE_CATEGORY_RE = /^[\p{L}\p{N}][\p{L}\p{N} _-]*(?![\s\S])/u;
const UNSAFE_TEXT_RE = /[\u0000-\u001f\u007f\u2028\u2029\u202a-\u202e\u2066-\u2069]/;
const UNSAFE_TEXT_GLOBAL_RE = /[\u0000-\u001f\u007f\u2028\u2029\u202a-\u202e\u2066-\u2069]/g;

const MANIFEST_KEYS = Object.freeze([
  'format',
  'id',
  'name',
  'author',
  'version',
  'category',
  'description',
  'license',
  'imageCount',
  'vectorVersion',
  'dictionaryVersion',
  'files',
]);
const MANIFEST_FILE_KEYS = Object.freeze(['file', 'sha256']);
const METADATA_KEYS = Object.freeze([
  'summary',
  'meaning',
  'visibleText',
  'emotion',
  'intent',
  'tone',
  'action',
  'useWhen',
  'avoidWhen',
  'keywords',
  'intensity',
  'enabled',
  'source',
]);
const METADATA_ARRAY_FIELDS = Object.freeze([
  'visibleText',
  'emotion',
  'intent',
  'tone',
  'action',
  'useWhen',
  'avoidWhen',
  'keywords',
]);

const CRC_TABLE = (() => {
  const table = new Int32Array(256);
  for (let n = 0; n < 256; n += 1) {
    let value = n;
    for (let bit = 0; bit < 8; bit += 1) {
      value = value & 1 ? 0xedb88320 ^ (value >>> 1) : value >>> 1;
    }
    table[n] = value;
  }
  return table;
})();

class StickerPackError extends Error {
  constructor(code, message) {
    super(message);
    this.name = 'StickerPackError';
    this.code = code;
  }
}

function fail(code, message) {
  throw new StickerPackError(code, message);
}

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function hasLoneSurrogate(value) {
  for (let i = 0; i < value.length; i += 1) {
    const code = value.charCodeAt(i);
    if (code >= 0xd800 && code <= 0xdbff) {
      const next = value.charCodeAt(i + 1);
      if (!(next >= 0xdc00 && next <= 0xdfff)) return true;
      i += 1;
    } else if (code >= 0xdc00 && code <= 0xdfff) {
      return true;
    }
  }
  return false;
}

function isValidPackVersion(value) {
  return typeof value === 'string' && PACK_VERSION_RE.test(value)
    && !UNSAFE_TEXT_RE.test(value) && !hasLoneSurrogate(value);
}

function isSafeCategory(value) {
  return typeof value === 'string' && value.length >= 1 && value.length <= 20
    && value === value.trim() && !UNSAFE_TEXT_RE.test(value) && SAFE_CATEGORY_RE.test(value);
}

function assertExactKeys(value, keys, label) {
  const allowed = new Set(keys);
  for (const key of Object.keys(value)) {
    if (!allowed.has(key)) fail('pack_schema_invalid', `${label} 包含不支持的字段：${key}`);
  }
  for (const key of keys) {
    if (!Object.prototype.hasOwnProperty.call(value, key)) {
      fail('pack_schema_invalid', `${label} 缺少字段：${key}`);
    }
  }
}

function requireText(value, label, { min = 0, max, allowEmpty = false, unsafe = true } = {}) {
  if (typeof value !== 'string') fail('pack_schema_invalid', `${label} 必须是字符串`);
  if (!allowEmpty && !value.trim()) fail('pack_schema_invalid', `${label} 不能为空`);
  if (!Number.isInteger(max) || value.length > max) {
    fail('pack_schema_invalid', `${label} 超过长度限制`);
  }
  if (min > 0 && value.length < min) fail('pack_schema_invalid', `${label} 过短`);
  if (hasLoneSurrogate(value) || (unsafe && UNSAFE_TEXT_RE.test(value))) {
    fail('pack_schema_invalid', `${label} 包含不安全字符`);
  }
  return value;
}

function cleanMetadataText(value, max) {
  return value
    .replace(UNSAFE_TEXT_GLOBAL_RE, ' ')
    .replace(/\s+/g, ' ')
    .trim()
    .slice(0, max);
}

function normalizeMetadata(raw, { decoding = false } = {}) {
  if (!isPlainObject(raw)) fail('pack_schema_invalid', '语义元数据必须是对象');
  const allowed = new Set(METADATA_KEYS);
  for (const key of Object.keys(raw)) {
    if (!allowed.has(key)) fail('pack_schema_invalid', `语义元数据包含不支持的字段：${key}`);
  }
  if (decoding && raw.source !== 'pack') {
    fail('pack_schema_invalid', '语义元数据的 source 必须是 pack');
  }

  if (raw.summary !== undefined && typeof raw.summary !== 'string') {
    fail('pack_schema_invalid', 'summary 必须是字符串');
  }
  if (raw.meaning !== undefined && typeof raw.meaning !== 'string') {
    fail('pack_schema_invalid', 'meaning 必须是字符串');
  }
  if ((raw.summary !== undefined && hasLoneSurrogate(raw.summary))
    || (raw.meaning !== undefined && hasLoneSurrogate(raw.meaning))) {
    fail('pack_schema_invalid', '语义元数据包含无效 Unicode 字符');
  }
  if (raw.intensity !== undefined
    && (!Number.isInteger(raw.intensity) || raw.intensity < 1 || raw.intensity > 5)) {
    fail('pack_schema_invalid', 'intensity 必须是 1 到 5 的整数');
  }
  if (raw.enabled !== undefined && typeof raw.enabled !== 'boolean') {
    fail('pack_schema_invalid', 'enabled 必须是布尔值');
  }
  for (const field of METADATA_ARRAY_FIELDS) {
    if (raw[field] !== undefined
      && (!Array.isArray(raw[field]) || raw[field].some(item => typeof item !== 'string'))) {
      fail('pack_schema_invalid', `${field} 必须是字符串数组`);
    }
    if (raw[field] !== undefined && raw[field].some(item => hasLoneSurrogate(item))) {
      fail('pack_schema_invalid', `${field} 包含无效 Unicode 字符`);
    }
  }

  const output = {};
  if (raw.summary !== undefined) output.summary = cleanMetadataText(raw.summary, 240);
  if (raw.meaning !== undefined) output.meaning = cleanMetadataText(raw.meaning, 480);
  for (const field of METADATA_ARRAY_FIELDS) {
    if (raw[field] === undefined) continue;
    const values = [];
    const seen = new Set();
    for (const item of raw[field]) {
      const clean = cleanMetadataText(item, 56);
      if (clean && !seen.has(clean)) {
        seen.add(clean);
        values.push(clean);
      }
      if (values.length >= 16) break;
    }
    output[field] = values;
  }
  if (raw.intensity !== undefined) output.intensity = raw.intensity;
  if (raw.enabled !== undefined) output.enabled = raw.enabled;

  if (!output.summary && !output.meaning) {
    fail('pack_schema_invalid', 'summary 或 meaning 至少填写一个');
  }
  output.source = 'pack';
  return output;
}

function crc32(buffer) {
  let crc = -1;
  for (let i = 0; i < buffer.length; i += 1) {
    crc = (crc >>> 8) ^ CRC_TABLE[(crc ^ buffer[i]) & 0xff];
  }
  return (crc ^ -1) >>> 0;
}

function sha256(buffer) {
  return crypto.createHash('sha256').update(buffer).digest('hex');
}

function parseJsonStrict(buffer, label) {
  let text;
  try {
    text = UTF8_DECODER.decode(buffer);
  } catch {
    fail('pack_json_invalid', `${label} 不是有效的 UTF-8`);
  }

  let parsed;
  try {
    parsed = JSON.parse(text);
  } catch {
    fail('pack_json_invalid', `${label} 不是有效的 JSON`);
  }

  // JSON.parse 会静默采用最后一个重键。这里在已验证的 JSON 文本上重新走一遍
  // 结构，按解码后的键名检测任意层级的重复键。
  let cursor = 0;
  const skipWhitespace = () => {
    while (cursor < text.length && /\s/.test(text[cursor])) cursor += 1;
  };
  const parseString = () => {
    const start = cursor;
    cursor += 1;
    while (cursor < text.length) {
      const char = text[cursor];
      if (char === '\\') {
        cursor += 2;
      } else {
        cursor += 1;
        if (char === '"') break;
      }
    }
    return JSON.parse(text.slice(start, cursor));
  };
  const parseValue = () => {
    skipWhitespace();
    const char = text[cursor];
    if (char === '"') {
      parseString();
      return;
    }
    if (char === '{') {
      cursor += 1;
      skipWhitespace();
      const keys = new Set();
      if (text[cursor] === '}') {
        cursor += 1;
        return;
      }
      while (cursor < text.length) {
        skipWhitespace();
        const key = parseString();
        if (keys.has(key)) fail('pack_json_duplicate_key', `${label} 包含重复键：${key}`);
        keys.add(key);
        skipWhitespace();
        cursor += 1; // colon
        parseValue();
        skipWhitespace();
        if (text[cursor] === '}') {
          cursor += 1;
          return;
        }
        cursor += 1; // comma
      }
      return;
    }
    if (char === '[') {
      cursor += 1;
      skipWhitespace();
      if (text[cursor] === ']') {
        cursor += 1;
        return;
      }
      while (cursor < text.length) {
        parseValue();
        skipWhitespace();
        if (text[cursor] === ']') {
          cursor += 1;
          return;
        }
        cursor += 1; // comma
      }
      return;
    }
    const token = text.slice(cursor).match(/^(?:true|false|null|-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?)/);
    cursor += token[0].length;
  };

  parseValue();
  return parsed;
}

function imageExtension(bytes) {
  if (!Buffer.isBuffer(bytes) || bytes.length < 4) return '';

  if (bytes.length >= 14 && /^(?:GIF87a|GIF89a)$/.test(bytes.toString('ascii', 0, 6))) {
    const width = bytes.readUInt16LE(6);
    const height = bytes.readUInt16LE(8);
    return width > 0 && height > 0 && width <= 8192 && height <= 8192
      && bytes[bytes.length - 1] === 0x3b ? 'gif' : '';
  }

  if (bytes.length >= 45
    && bytes.subarray(0, 8).equals(Buffer.from('89504e470d0a1a0a', 'hex'))
    && bytes.toString('ascii', 12, 16) === 'IHDR'
    && bytes.readUInt32BE(16) > 0 && bytes.readUInt32BE(16) <= 8192
    && bytes.readUInt32BE(20) > 0 && bytes.readUInt32BE(20) <= 8192
    && bytes.toString('ascii', bytes.length - 8, bytes.length - 4) === 'IEND') {
    return 'png';
  }

  if (bytes.length >= 16 && bytes[0] === 0xff && bytes[1] === 0xd8
    && bytes[bytes.length - 2] === 0xff && bytes[bytes.length - 1] === 0xd9) {
    return 'jpg';
  }

  if (bytes.length >= 20 && bytes.toString('ascii', 0, 4) === 'RIFF'
    && bytes.toString('ascii', 8, 12) === 'WEBP'
    && bytes.readUInt32LE(4) + 8 === bytes.length) {
    return 'webp';
  }

  return '';
}

function validateManifest(raw) {
  if (!isPlainObject(raw)) fail('pack_manifest_invalid', 'manifest.json 必须是对象');
  assertExactKeys(raw, MANIFEST_KEYS, 'manifest.json');
  if (raw.format !== PACK_FORMAT) fail('pack_manifest_invalid', '不支持的表情资源包格式');
  if (typeof raw.id !== 'string' || !PACK_ID_RE.test(raw.id)) {
    fail('pack_manifest_invalid', 'manifest id 不合法');
  }
  requireText(raw.name, 'manifest name', { max: 64 });
  requireText(raw.author, 'manifest author', { max: 64 });
  if (!isValidPackVersion(raw.version)) {
    fail('pack_manifest_invalid', 'manifest version 必须是规范三段版本');
  }
  if (!isSafeCategory(raw.category)) {
    fail('pack_manifest_invalid', 'manifest category 必须是 1 到 20 字符的安全分类');
  }
  requireText(raw.description, 'manifest description', { max: 500, allowEmpty: true });
  requireText(raw.license, 'manifest license', { max: 200 });
  if (!Number.isInteger(raw.imageCount) || raw.imageCount < 1 || raw.imageCount > MAX_IMAGES) {
    fail('pack_manifest_invalid', 'manifest imageCount 超出范围');
  }
  if (!Number.isSafeInteger(raw.vectorVersion) || raw.vectorVersion < 0) {
    fail('pack_manifest_invalid', 'manifest vectorVersion 不合法');
  }
  if (!Number.isSafeInteger(raw.dictionaryVersion) || raw.dictionaryVersion < 0) {
    fail('pack_manifest_invalid', 'manifest dictionaryVersion 不合法');
  }
  if (!Array.isArray(raw.files) || raw.files.length !== raw.imageCount) {
    fail('pack_manifest_invalid', 'manifest files 数量与 imageCount 不一致');
  }

  const files = new Set();
  const hashes = new Set();
  for (const item of raw.files) {
    if (!isPlainObject(item)) fail('pack_manifest_invalid', 'manifest 文件项必须是对象');
    assertExactKeys(item, MANIFEST_FILE_KEYS, 'manifest 文件项');
    if (typeof item.file !== 'string' || !IMAGE_FILE_RE.test(item.file)) {
      fail('pack_manifest_invalid', 'manifest 图片路径不合法');
    }
    if (typeof item.sha256 !== 'string' || !HASH_RE.test(item.sha256)) {
      fail('pack_manifest_invalid', 'manifest 图片哈希不合法');
    }
    if (files.has(item.file)) fail('pack_manifest_invalid', `manifest 图片路径重复：${item.file}`);
    if (hashes.has(item.sha256)) fail('pack_manifest_invalid', 'manifest 图片哈希重复');
    files.add(item.file);
    hashes.add(item.sha256);
  }
  return raw;
}

function validateVectorsRoot(raw) {
  if (!isPlainObject(raw)) fail('pack_vectors_invalid', 'vectors.json 必须是对象');
  for (const key of Object.keys(raw)) {
    if (!HASH_RE.test(key)) fail('pack_vectors_invalid', `vectors.json 包含无效哈希键：${key}`);
  }
  return raw;
}

function storedVectorMatches(stored, built) {
  if (!isPlainObject(stored)) return false;
  const keys = Object.keys(stored);
  if (keys.length !== 2 || !Object.prototype.hasOwnProperty.call(stored, 'version')
    || !Object.prototype.hasOwnProperty.call(stored, 'values')) return false;
  if (stored.version !== VECTOR_VERSION || !isPlainObject(stored.values)) return false;
  const actualKeys = Object.keys(stored.values);
  const expectedKeys = Object.keys(built.values);
  if (actualKeys.length !== expectedKeys.length) return false;
  for (const key of expectedKeys) {
    if (!Object.prototype.hasOwnProperty.call(stored.values, key)) return false;
    const value = stored.values[key];
    if (typeof value !== 'number' || !Number.isFinite(value) || value <= 0
      || value !== built.values[key]) return false;
  }
  return true;
}

function allowedZipFlags(method, flags) {
  if (flags & ~0x080e) return false;
  if (method !== 8 && (flags & 0x0006)) return false;
  return true;
}

function externalEntryIsSafe(externalAttributes) {
  const unixMode = externalAttributes >>> 16;
  if (unixMode) {
    const kind = unixMode & 0o170000;
    if (kind && kind !== 0o100000) return false;
  }
  const dosAttributes = externalAttributes & 0xffff;
  if (dosAttributes & 0x10) return false; // 目录
  if (dosAttributes & 0x400) return false; // 重解析点
  return true;
}

function readZipEntries(buffer) {
  if (!Buffer.isBuffer(buffer)) fail('pack_archive_invalid', '表情包输入必须是 Buffer');
  if (buffer.length > MAX_PACKAGE_BYTES) {
    fail('pack_size_exceeded', '表情包超过 16 MiB 限制');
  }
  if (buffer.length < 22) fail('pack_archive_invalid', '文件不是有效的 ZIP');

  let eocd = -1;
  const earliest = Math.max(0, buffer.length - 22 - 65535);
  for (let offset = buffer.length - 22; offset >= earliest; offset -= 1) {
    if (buffer.readUInt32LE(offset) === 0x06054b50) {
      eocd = offset;
      break;
    }
  }
  if (eocd < 0 || eocd + 22 !== buffer.length) {
    fail('pack_archive_invalid', 'ZIP 缺少完整的 EOCD');
  }
  if (buffer.readUInt16LE(eocd + 20) !== 0) {
    fail('pack_archive_invalid', 'ZIP 注释不属于表情包格式');
  }

  const diskNumber = buffer.readUInt16LE(eocd + 4);
  const centralDisk = buffer.readUInt16LE(eocd + 6);
  const diskEntries = buffer.readUInt16LE(eocd + 8);
  const totalEntries = buffer.readUInt16LE(eocd + 10);
  const centralSize = buffer.readUInt32LE(eocd + 12);
  const centralOffset = buffer.readUInt32LE(eocd + 16);
  if (diskNumber !== 0 || centralDisk !== 0 || diskEntries !== totalEntries
    || totalEntries === 0xffff || centralSize === 0xffffffff || centralOffset === 0xffffffff) {
    fail('pack_archive_invalid', '不支持分卷或 ZIP64 表情包');
  }
  if (totalEntries < 3 || totalEntries > MAX_FILES) {
    fail('pack_archive_invalid', 'ZIP 文件数量超出表情包范围');
  }
  if (centralOffset > eocd || centralSize > eocd - centralOffset
    || centralOffset + centralSize !== eocd) {
    fail('pack_archive_invalid', 'ZIP 中央目录越界');
  }

  const entries = new Map();
  const ranges = [];
  const seenNames = new Set();
  let totalUncompressed = 0;
  let cursor = centralOffset;

  for (let index = 0; index < totalEntries; index += 1) {
    if (cursor + 46 > eocd || buffer.readUInt32LE(cursor) !== 0x02014b50) {
      fail('pack_archive_invalid', 'ZIP 中央目录损坏');
    }
    const flags = buffer.readUInt16LE(cursor + 8);
    const method = buffer.readUInt16LE(cursor + 10);
    const crc = buffer.readUInt32LE(cursor + 16);
    const compressedSize = buffer.readUInt32LE(cursor + 20);
    const uncompressedSize = buffer.readUInt32LE(cursor + 24);
    const nameLength = buffer.readUInt16LE(cursor + 28);
    const extraLength = buffer.readUInt16LE(cursor + 30);
    const commentLength = buffer.readUInt16LE(cursor + 32);
    const diskStart = buffer.readUInt16LE(cursor + 34);
    const externalAttributes = buffer.readUInt32LE(cursor + 38);
    const localOffset = buffer.readUInt32LE(cursor + 42);
    const next = cursor + 46 + nameLength + extraLength + commentLength;

    if (next > eocd || commentLength !== 0 || diskStart !== 0) {
      fail('pack_archive_invalid', 'ZIP 中央目录项不合法');
    }
    if (compressedSize === 0xffffffff || uncompressedSize === 0xffffffff
      || localOffset === 0xffffffff) {
      fail('pack_archive_invalid', '不支持 ZIP64 文件项');
    }
    if (method !== 0 && method !== 8) {
      fail('pack_compression_unsupported', '只支持 store 或 deflate 压缩');
    }
    if (!allowedZipFlags(method, flags)) {
      fail('pack_archive_invalid', 'ZIP 使用了不支持或加密的标志位');
    }
    if (!externalEntryIsSafe(externalAttributes)) {
      fail('pack_entry_type_invalid', 'ZIP 不允许目录、链接或特殊文件');
    }

    const nameBytes = buffer.subarray(cursor + 46, cursor + 46 + nameLength);
    const name = nameBytes.toString('latin1');
    if (!name.length || seenNames.has(name)) {
      fail(name.length ? 'pack_entry_duplicate' : 'pack_entry_path_invalid', 'ZIP 路径为空或重复');
    }
    seenNames.add(name);
    const isJson = name === 'manifest.json' || name === 'semantics.json' || name === 'vectors.json';
    if (!isJson && !IMAGE_FILE_RE.test(name)) {
      fail('pack_entry_path_invalid', `ZIP 包含不允许的文件：${name}`);
    }
    const limit = name === 'manifest.json' ? MAX_MANIFEST_BYTES
      : name === 'semantics.json' ? MAX_SEMANTICS_BYTES
        : name === 'vectors.json' ? MAX_VECTORS_BYTES
          : MAX_IMAGE_BYTES;
    if (uncompressedSize > limit) {
      fail(name.startsWith('images/') ? 'pack_image_too_large' : 'pack_json_too_large',
        `${name} 超过大小限制`);
    }
    if (method === 0 && compressedSize !== uncompressedSize) {
      fail('pack_archive_invalid', `ZIP store 项大小不一致：${name}`);
    }
    totalUncompressed += uncompressedSize;
    if (totalUncompressed > MAX_UNCOMPRESSED_BYTES) {
      fail('pack_size_exceeded', 'ZIP 解压总量超过 32 MiB 限制');
    }

    if (localOffset + 30 > centralOffset || buffer.readUInt32LE(localOffset) !== 0x04034b50) {
      fail('pack_archive_invalid', `ZIP 本地头损坏：${name}`);
    }
    const localFlags = buffer.readUInt16LE(localOffset + 6);
    const localMethod = buffer.readUInt16LE(localOffset + 8);
    const localCrc = buffer.readUInt32LE(localOffset + 14);
    const localCompressedSize = buffer.readUInt32LE(localOffset + 18);
    const localUncompressedSize = buffer.readUInt32LE(localOffset + 22);
    const localNameLength = buffer.readUInt16LE(localOffset + 26);
    const localExtraLength = buffer.readUInt16LE(localOffset + 28);
    const localNameStart = localOffset + 30;
    const dataStart = localNameStart + localNameLength + localExtraLength;
    if (dataStart > centralOffset || compressedSize > centralOffset - dataStart) {
      fail('pack_archive_invalid', `ZIP 数据越界：${name}`);
    }
    if (localFlags !== flags || localMethod !== method) {
      fail('pack_archive_invalid', `ZIP 本地头与中央目录不一致：${name}`);
    }
    if (!buffer.subarray(localNameStart, localNameStart + localNameLength).equals(nameBytes)) {
      fail('pack_archive_invalid', `ZIP 本地文件名不一致：${name}`);
    }

    const usesDescriptor = Boolean(flags & 0x0008);
    if (!usesDescriptor) {
      if (localCrc !== crc || localCompressedSize !== compressedSize
        || localUncompressedSize !== uncompressedSize) {
        fail('pack_archive_invalid', `ZIP 本地头校验值不一致：${name}`);
      }
    } else if ((localCrc !== 0 && localCrc !== crc)
      || (localCompressedSize !== 0 && localCompressedSize !== compressedSize)
      || (localUncompressedSize !== 0 && localUncompressedSize !== uncompressedSize)) {
      fail('pack_archive_invalid', `ZIP 数据描述符前的本地值不一致：${name}`);
    }

    let descriptorEnd = dataStart + compressedSize;
    if (usesDescriptor) {
      let descriptor = descriptorEnd;
      let descriptorOffset = 0;
      if (descriptor + 4 <= centralOffset && buffer.readUInt32LE(descriptor) === 0x08074b50) {
        descriptorOffset = 4;
      }
      const descriptorLength = 12 + descriptorOffset;
      if (descriptor + descriptorLength > centralOffset) {
        fail('pack_archive_invalid', `ZIP 数据描述符越界：${name}`);
      }
      const descriptorCrc = buffer.readUInt32LE(descriptor + descriptorOffset);
      const descriptorCompressed = buffer.readUInt32LE(descriptor + descriptorOffset + 4);
      const descriptorUncompressed = buffer.readUInt32LE(descriptor + descriptorOffset + 8);
      if (descriptorCrc !== crc || descriptorCompressed !== compressedSize
        || descriptorUncompressed !== uncompressedSize) {
        fail('pack_archive_invalid', `ZIP 数据描述符校验失败：${name}`);
      }
      descriptorEnd = descriptor + descriptorLength;
    }

    let data;
    const compressed = buffer.subarray(dataStart, dataStart + compressedSize);
    if (method === 0) {
      data = Buffer.from(compressed);
    } else {
      try {
        data = zlib.inflateRawSync(compressed, {
          maxOutputLength: Math.max(1, uncompressedSize),
        });
      } catch {
        fail('pack_archive_invalid', `ZIP DEFLATE 数据损坏：${name}`);
      }
    }
    if (data.length !== uncompressedSize || crc32(data) !== crc) {
      fail('pack_archive_invalid', `ZIP CRC 或大小校验失败：${name}`);
    }

    entries.set(name, data);
    ranges.push({ name, start: localOffset, end: descriptorEnd });
    cursor = next;
  }

  if (cursor !== centralOffset + centralSize) {
    fail('pack_archive_invalid', 'ZIP 中央目录长度不一致');
  }
  ranges.sort((left, right) => left.start - right.start);
  for (let i = 1; i < ranges.length; i += 1) {
    if (ranges[i].start < ranges[i - 1].end) {
      fail('pack_archive_invalid', 'ZIP 本地文件数据互相重叠');
    }
  }
  return entries;
}

function encodeZip(entries) {
  const localParts = [];
  const centralParts = [];
  let offset = 0;
  const dosTime = 0;
  const dosDate = (1 << 5) | 1; // 1980-01-01，保证相同输入导出结果稳定

  for (const entry of entries) {
    const name = Buffer.from(entry.name, 'ascii');
    const data = entry.data;
    let method = 0;
    let payload = data;
    if (entry.deflate) {
      const compressed = zlib.deflateRawSync(data, { level: 9 });
      if (compressed.length < data.length) {
        method = 8;
        payload = compressed;
      }
    }
    const crc = crc32(data);

    const local = Buffer.alloc(30);
    local.writeUInt32LE(0x04034b50, 0);
    local.writeUInt16LE(20, 4);
    local.writeUInt16LE(0, 6);
    local.writeUInt16LE(method, 8);
    local.writeUInt16LE(dosTime, 10);
    local.writeUInt16LE(dosDate, 12);
    local.writeUInt32LE(crc, 14);
    local.writeUInt32LE(payload.length, 18);
    local.writeUInt32LE(data.length, 22);
    local.writeUInt16LE(name.length, 26);
    local.writeUInt16LE(0, 28);

    const central = Buffer.alloc(46);
    central.writeUInt32LE(0x02014b50, 0);
    central.writeUInt16LE(20, 4);
    central.writeUInt16LE(20, 6);
    central.writeUInt16LE(0, 8);
    central.writeUInt16LE(method, 10);
    central.writeUInt16LE(dosTime, 12);
    central.writeUInt16LE(dosDate, 14);
    central.writeUInt32LE(crc, 16);
    central.writeUInt32LE(payload.length, 20);
    central.writeUInt32LE(data.length, 24);
    central.writeUInt16LE(name.length, 28);
    central.writeUInt16LE(0, 30);
    central.writeUInt16LE(0, 32);
    central.writeUInt16LE(0, 34);
    central.writeUInt16LE(0, 36);
    central.writeUInt32LE(0, 38);
    central.writeUInt32LE(offset, 42);

    localParts.push(local, name, payload);
    centralParts.push(central, name);
    offset += local.length + name.length + payload.length;
  }

  const central = Buffer.concat(centralParts);
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(0, 4);
  eocd.writeUInt16LE(0, 6);
  eocd.writeUInt16LE(entries.length, 8);
  eocd.writeUInt16LE(entries.length, 10);
  eocd.writeUInt32LE(central.length, 12);
  eocd.writeUInt32LE(offset, 16);
  eocd.writeUInt16LE(0, 20);
  return Buffer.concat([...localParts, central, eocd]);
}

function buildManifest(info, files) {
  if (!isPlainObject(info)) fail('pack_input_invalid', 'encodePack info 必须是对象');
  if (typeof info.id !== 'string' || !PACK_ID_RE.test(info.id)) {
    fail('pack_input_invalid', 'id 必须以小写字母开头，只含小写字母、数字和短横线，最长 48');
  }
  requireText(info.name, 'name', { max: 64 });
  requireText(info.author, 'author', { max: 64 });
  if (!isValidPackVersion(info.version)) {
    fail('pack_input_invalid', 'version 必须是规范三段版本');
  }
  if (!isSafeCategory(info.category)) {
    fail('pack_input_invalid', 'category 必须是 1 到 20 字符的安全分类');
  }
  const description = info.description === undefined
    ? ''
    : requireText(info.description, 'description', { max: 500, allowEmpty: true });
  requireText(info.license, 'license', { max: 200 });

  return {
    format: PACK_FORMAT,
    id: info.id,
    name: info.name,
    author: info.author,
    version: info.version,
    category: info.category,
    description,
    license: info.license,
    imageCount: files.length,
    vectorVersion: VECTOR_VERSION,
    dictionaryVersion: DICTIONARY_VERSION,
    files: files.map(item => ({ file: item.file, sha256: item.hash })),
  };
}

function encodePack(info, rows) {
  if (!Array.isArray(rows) || !rows.length) {
    fail('pack_input_invalid', 'rows 至少需要一张图片');
  }

  const unique = [];
  const byHash = new Map();
  let totalImageBytes = 0;
  for (const row of rows) {
    if (!isPlainObject(row) || !Buffer.isBuffer(row.bytes)) {
      fail('pack_input_invalid', 'rows 每项必须包含 Buffer bytes 和 metadata');
    }
    if (row.bytes.length > MAX_IMAGE_BYTES) {
      fail('pack_image_too_large', '单张图片超过 4 MiB 限制');
    }
    const extension = imageExtension(row.bytes);
    if (!extension) fail('pack_image_invalid', '图片内容无效，只支持 PNG/JPG/GIF/WebP');
    const hash = sha256(row.bytes);
    if (byHash.has(hash)) continue;
    if (unique.length >= MAX_IMAGES) fail('pack_image_count_invalid', '图片数量不能超过 200 张');

    const metadata = normalizeMetadata(row.metadata);
    totalImageBytes += row.bytes.length;
    if (totalImageBytes > MAX_UNCOMPRESSED_BYTES) {
      fail('pack_size_exceeded', '解压后的文件总量超过 32 MiB 限制');
    }
    const record = {
      file: `images/${String(unique.length + 1).padStart(3, '0')}.${extension}`,
      hash,
      bytes: row.bytes,
      metadata,
    };
    byHash.set(hash, record);
    unique.push(record);
  }

  if (!unique.length) fail('pack_image_count_invalid', '图片数量必须为 1 到 200 张');
  const manifest = buildManifest(info, unique);
  const semantics = {};
  const vectors = {};
  for (const item of [...unique].sort((left, right) => left.hash.localeCompare(right.hash))) {
    semantics[item.hash] = item.metadata;
    vectors[item.hash] = buildVector(item.metadata);
  }

  const manifestBytes = Buffer.from(JSON.stringify(manifest), 'utf8');
  const semanticsBytes = Buffer.from(JSON.stringify(semantics), 'utf8');
  const vectorsBytes = Buffer.from(JSON.stringify(vectors), 'utf8');
  if (manifestBytes.length > MAX_MANIFEST_BYTES) {
    fail('pack_json_too_large', 'manifest.json 超过 128 KiB 限制');
  }
  if (semanticsBytes.length > MAX_SEMANTICS_BYTES) {
    fail('pack_json_too_large', 'semantics.json 超过 2 MiB 限制');
  }
  if (vectorsBytes.length > MAX_VECTORS_BYTES) {
    fail('pack_json_too_large', 'vectors.json 超过 4 MiB 限制');
  }
  if (totalImageBytes + manifestBytes.length + semanticsBytes.length + vectorsBytes.length
    > MAX_UNCOMPRESSED_BYTES) {
    fail('pack_size_exceeded', '解压后的文件总量超过 32 MiB 限制');
  }

  const archive = encodeZip([
    { name: 'manifest.json', data: manifestBytes, deflate: true },
    { name: 'semantics.json', data: semanticsBytes, deflate: true },
    { name: 'vectors.json', data: vectorsBytes, deflate: true },
    ...unique.map(item => ({ name: item.file, data: item.bytes, deflate: false })),
  ]);
  if (archive.length > MAX_PACKAGE_BYTES) {
    fail('pack_size_exceeded', '表情包超过 16 MiB 限制');
  }
  return archive;
}

function decodePack(buffer) {
  const entries = readZipEntries(buffer);
  if (!entries.has('manifest.json')) fail('pack_file_missing', '缺少 manifest.json');
  if (!entries.has('semantics.json')) fail('pack_file_missing', '缺少 semantics.json');

  const manifestBytes = entries.get('manifest.json');
  const semanticsBytes = entries.get('semantics.json');
  const manifest = validateManifest(parseJsonStrict(manifestBytes, 'manifest.json'));
  const semanticsRaw = parseJsonStrict(semanticsBytes, 'semantics.json');
  if (!isPlainObject(semanticsRaw)) fail('pack_semantics_invalid', 'semantics.json 必须是对象');

  const expectedHashes = new Set(manifest.files.map(item => item.sha256));
  const semanticKeys = Object.keys(semanticsRaw);
  if (semanticKeys.length !== expectedHashes.size
    || semanticKeys.some(hash => !HASH_RE.test(hash) || !expectedHashes.has(hash))) {
    fail('pack_semantics_invalid', 'semantics.json 必须与图片哈希一一对应');
  }

  const archiveImages = [...entries.keys()].filter(name => name.startsWith('images/')).sort();
  const manifestImages = manifest.files.map(item => item.file).sort();
  if (archiveImages.length !== manifestImages.length
    || archiveImages.some((name, index) => name !== manifestImages[index])) {
    fail('pack_manifest_invalid', 'ZIP 图片列表与 manifest files 不一致');
  }

  let vectorsRaw = {};
  if (entries.has('vectors.json')) {
    vectorsRaw = validateVectorsRoot(parseJsonStrict(entries.get('vectors.json'), 'vectors.json'));
  }
  for (const hash of Object.keys(vectorsRaw)) {
    if (!expectedHashes.has(hash)) fail('pack_vectors_invalid', 'vectors.json 包含未知图片哈希');
  }

  let rebuilt = 0;
  const manifestVersionsCurrent = manifest.vectorVersion === VECTOR_VERSION
    && manifest.dictionaryVersion === DICTIONARY_VERSION;
  const rows = manifest.files.map(item => {
    const bytes = entries.get(item.file);
    if (!bytes) fail('pack_manifest_invalid', `缺少图片：${item.file}`);
    const hash = sha256(bytes);
    if (hash !== item.sha256) fail('pack_hash_mismatch', `图片哈希不匹配：${item.file}`);
    const expectedExtension = item.file.slice(item.file.lastIndexOf('.') + 1);
    const actualExtension = imageExtension(bytes);
    if (!actualExtension) fail('pack_image_invalid', `图片内容无效：${item.file}`);
    if (actualExtension !== expectedExtension) {
      fail('pack_image_type_mismatch', `图片扩展名与真实类型不匹配：${item.file}`);
    }

    const metadata = normalizeMetadata(semanticsRaw[hash], { decoding: true });
    const built = buildVector(metadata);
    const valid = manifestVersionsCurrent && storedVectorMatches(vectorsRaw[hash], built);
    if (!valid) rebuilt += 1;
    return { file: item.file, hash, bytes, metadata, vector: valid ? vectorsRaw[hash] : built };
  });

  return { manifest, rows, rebuilt };
}

module.exports = {
  PACK_FORMAT,
  PACK_ID_RE,
  PACK_VERSION_RE,
  MAX_PACKAGE_BYTES,
  DICTIONARY_VERSION,
  StickerPackError,
  encodePack,
  decodePack,
};
