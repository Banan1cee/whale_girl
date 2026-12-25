'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const zlib = require('node:zlib');
const { buildVector } = require('../src/core/stickerVectors');
const { encodePack, decodePack, StickerPackError } = require('../src/adapters/stickerPackArchive');
const { VERSION: PACK_VERSION } = require('../src/adapters/stickerPacks');

const sha = value => crypto.createHash('sha256').update(value).digest('hex');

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

function crc32(buffer) {
  let crc = -1;
  for (const byte of buffer) crc = (crc >>> 8) ^ CRC_TABLE[(crc ^ byte) & 0xff];
  return (crc ^ -1) >>> 0;
}

function pngChunk(type, data) {
  const name = Buffer.from(type, 'ascii');
  const output = Buffer.alloc(12 + data.length);
  output.writeUInt32BE(data.length, 0);
  name.copy(output, 4);
  data.copy(output, 8);
  output.writeUInt32BE(crc32(Buffer.concat([name, data])), 8 + data.length);
  return output;
}

function makePng(seed = 1) {
  const header = Buffer.alloc(13);
  header.writeUInt32BE(1, 0);
  header.writeUInt32BE(1, 4);
  header[8] = 8;
  header[9] = 2;
  const pixels = zlib.deflateSync(Buffer.from([0, seed & 0xff, (seed * 3) & 0xff, (seed * 7) & 0xff]));
  return Buffer.concat([
    Buffer.from('89504e470d0a1a0a', 'hex'),
    pngChunk('IHDR', header),
    pngChunk('IDAT', pixels),
    pngChunk('IEND', Buffer.alloc(0)),
  ]);
}

function makeGif() {
  return Buffer.from('R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==', 'base64');
}

function makeJpg(seed = 1) {
  return Buffer.from([
    0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10,
    0x4a, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00,
    0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
    seed & 0xff,
    0xff, 0xd9,
  ]);
}

function makeWebp(seed = 1, size = 32) {
  const output = Buffer.alloc(Math.max(24, size));
  output.write('RIFF', 0, 'ascii');
  output.writeUInt32LE(output.length - 8, 4);
  output.write('WEBP', 8, 'ascii');
  output.write('VP8 ', 12, 'ascii');
  output.writeUInt32LE(Math.max(4, output.length - 20), 16);
  output.writeUInt32LE(seed >>> 0, 20);
  if (output.length > 24) output[output.length - 1] = seed & 0xff;
  return output;
}

const images = {
  png: makePng(1),
  gif: makeGif(),
  jpg: makeJpg(2),
  webp: makeWebp(3),
};

const baseInfo = {
  id: 'happy-pack',
  name: '开心表情包',
  author: '测试作者',
  version: '1.1.0',
  category: '日常交流',
  description: '测试打包与回读',
  license: '仅供测试使用',
};

function metadata(summary, extra = {}) {
  return {
    summary,
    meaning: summary + '的具体含义',
    visibleText: ['HIGH FIVE'],
    emotion: ['开心'],
    intent: ['庆祝'],
    tone: ['热情'],
    action: ['击掌'],
    useWhen: ['朋友完成目标'],
    avoidWhen: ['严肃道歉'],
    keywords: ['击掌', '庆祝'],
    intensity: 4,
    enabled: true,
    source: 'pack',
    ...extra,
  };
}

function makeZip(entries, {
  method = 8,
  externalAttributes = 0,
  eocdComment = Buffer.alloc(0),
} = {}) {
  const locals = [];
  const centrals = [];
  let offset = 0;
  for (const entry of entries) {
    const name = Buffer.from(entry.name, 'ascii');
    const data = Buffer.isBuffer(entry.data) ? entry.data : Buffer.from(String(entry.data), 'utf8');
    const entryMethod = entry.method === undefined ? method : entry.method;
    const payload = entryMethod === 0 ? data : zlib.deflateRawSync(data);
    const checksum = entry.crc === undefined ? crc32(data) : entry.crc;
    const attrs = entry.externalAttributes === undefined ? externalAttributes : entry.externalAttributes;

    const local = Buffer.alloc(30);
    local.writeUInt32LE(0x04034b50, 0);
    local.writeUInt16LE(20, 4);
    local.writeUInt16LE(0, 6);
    local.writeUInt16LE(entryMethod, 8);
    local.writeUInt32LE(checksum, 14);
    local.writeUInt32LE(payload.length, 18);
    local.writeUInt32LE(data.length, 22);
    local.writeUInt16LE(name.length, 26);

    const central = Buffer.alloc(46);
    central.writeUInt32LE(0x02014b50, 0);
    central.writeUInt16LE(0x0314, 4);
    central.writeUInt16LE(20, 6);
    central.writeUInt16LE(0, 8);
    central.writeUInt16LE(entryMethod, 10);
    central.writeUInt32LE(checksum, 16);
    central.writeUInt32LE(payload.length, 20);
    central.writeUInt32LE(data.length, 24);
    central.writeUInt16LE(name.length, 28);
    central.writeUInt16LE(0, 30);
    central.writeUInt16LE(0, 32);
    central.writeUInt16LE(0, 34);
    central.writeUInt16LE(0, 36);
    central.writeUInt32LE(attrs, 38);
    central.writeUInt32LE(offset, 42);

    locals.push(local, name, payload);
    centrals.push(central, name);
    offset += local.length + name.length + payload.length;
  }
  const central = Buffer.concat(centrals);
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(entries.length, 8);
  eocd.writeUInt16LE(entries.length, 10);
  eocd.writeUInt32LE(central.length, 12);
  eocd.writeUInt32LE(offset, 16);
  eocd.writeUInt16LE(eocdComment.length, 20);
  return Buffer.concat([...locals, central, eocd, eocdComment]);
}

function makePackFixture({
  info = baseInfo,
  rows = [
    { file: 'images/001.png', bytes: images.png, metadata: metadata('击掌庆祝') },
    { file: 'images/002.gif', bytes: images.gif, metadata: metadata('开心挥手') },
  ],
  includeVectors = true,
} = {}) {
  const files = rows.map(row => ({ file: row.file, sha256: sha(row.bytes) }));
  const manifest = {
    format: 'whale-sticker-pack/1',
    id: info.id,
    name: info.name,
    author: info.author,
    version: info.version,
    category: info.category,
    description: info.description,
    license: info.license,
    imageCount: rows.length,
    vectorVersion: 1,
    dictionaryVersion: 1,
    files,
  };
  const semantics = {};
  const vectors = {};
  for (const row of rows) {
    const hash = sha(row.bytes);
    semantics[hash] = row.metadata;
    vectors[hash] = buildVector(row.metadata);
  }
  const entries = [
    { name: 'manifest.json', data: Buffer.from(JSON.stringify(manifest), 'utf8') },
    { name: 'semantics.json', data: Buffer.from(JSON.stringify(semantics), 'utf8') },
  ];
  if (includeVectors) {
    entries.push({ name: 'vectors.json', data: Buffer.from(JSON.stringify(vectors), 'utf8') });
  }
  for (const row of rows) entries.push({ name: row.file, data: row.bytes });
  return { manifest, semantics, vectors, entries };
}

function replaceEntry(entries, name, data) {
  return entries.map(entry => entry.name === name
    ? { ...entry, data: Buffer.isBuffer(data) ? data : Buffer.from(data, 'utf8') }
    : entry);
}

test('encodePack 支持规范三段版本，四种图片可回读且按内容去重', () => {
  assert.equal(PACK_VERSION.test('1.1.0'), true);
  const rows = [
    { bytes: images.png, metadata: metadata('PNG 击掌') },
    { bytes: images.gif, metadata: metadata('GIF 挥手') },
    { bytes: images.jpg, metadata: metadata('JPG 点赞') },
    { bytes: images.webp, metadata: metadata('WebP 庆祝') },
    { bytes: images.gif, metadata: metadata('重复内容应被忽略') },
  ];
  const archive = encodePack({ ...baseInfo, version: '1.1.0' }, rows);
  assert.ok(Buffer.isBuffer(archive));
  assert.ok(archive.length < 16 * 1024 * 1024);

  const decoded = decodePack(archive);
  assert.equal(decoded.manifest.version, '1.1.0');
  assert.equal(decoded.manifest.imageCount, 4);
  assert.deepEqual(decoded.manifest.files.map(item => item.file), [
    'images/001.png',
    'images/002.gif',
    'images/003.jpg',
    'images/004.webp',
  ]);
  assert.equal(decoded.rows.length, 4);
  assert.equal(decoded.rebuilt, 0);
  assert.deepEqual(decoded.rows[1].bytes, images.gif);
  assert.equal(decoded.rows[1].metadata.summary, 'GIF 挥手');
  for (const row of decoded.rows) {
    assert.equal(row.metadata.source, 'pack');
    assert.deepEqual(row.vector, buildVector(row.metadata));
  }
  assert.equal(new Set(decoded.rows.map(row => row.hash)).size, 4);
});

test('规范三段版本与 stickerPacks.VERSION 一致，非法版本被拒绝', () => {
  const rows = [{ bytes: images.gif, metadata: metadata('挥手') }];
  for (const version of ['0.0.0', '1.2.3', '999999999.12.0']) {
    assert.equal(PACK_VERSION.test(version), true);
    assert.equal(decodePack(encodePack({ ...baseInfo, version }, rows)).manifest.version, version);
  }
  for (const version of ['01.2.3', '1.2', 'v1.2.3', '1.2.3-beta', '1.2.3.4', '1.2.3\n']) {
    assert.equal(PACK_VERSION.test(version), false);
    assert.throws(() => encodePack({ ...baseInfo, version }, rows), StickerPackError);
  }
});

test('decodePack 接受 store 和 deflate，缺少、过时或错误的向量会重建', () => {
  const fixture = makePackFixture();
  for (const method of [0, 8]) {
    const decoded = decodePack(makeZip(fixture.entries, { method }));
    assert.equal(decoded.rebuilt, 0);
    assert.deepEqual(decoded.rows[0].vector, fixture.vectors[decoded.rows[0].hash]);
  }

  const noVectors = decodePack(makeZip(makePackFixture({ includeVectors: false }).entries, { method: 8 }));
  assert.equal(noVectors.rebuilt, 2);
  for (const row of noVectors.rows) assert.deepEqual(row.vector, buildVector(row.metadata));

  const staleHash = sha(images.png);
  const staleFixture = makePackFixture();
  staleFixture.vectors[staleHash] = {
    version: 1,
    values: { ...staleFixture.vectors[staleHash].values, 'emotion:开心': 999 },
  };
  const staleEntries = replaceEntry(
    staleFixture.entries,
    'vectors.json',
    JSON.stringify(staleFixture.vectors),
  );
  const stale = decodePack(makeZip(staleEntries, { method: 8 }));
  assert.equal(stale.rebuilt, 1);
  assert.deepEqual(stale.rows[0].vector, buildVector(stale.rows[0].metadata));

  const oldEntryFixture = makePackFixture();
  oldEntryFixture.vectors[staleHash] = {
    version: 0,
    values: buildVector(oldEntryFixture.semantics[staleHash]).values,
  };
  const oldEntry = decodePack(makeZip(replaceEntry(
    oldEntryFixture.entries,
    'vectors.json',
    JSON.stringify(oldEntryFixture.vectors),
  )));
  assert.equal(oldEntry.rebuilt, 1);
});

test('清单向量版本或字典版本过期时全部重建，不拒绝旧包', () => {
  for (const field of ['vectorVersion', 'dictionaryVersion']) {
    const fixture = makePackFixture();
    fixture.manifest[field] = 0;
    const entries = replaceEntry(
      fixture.entries,
      'manifest.json',
      JSON.stringify(fixture.manifest),
    );
    const decoded = decodePack(makeZip(entries));
    assert.equal(decoded.rebuilt, fixture.manifest.imageCount, field);
    for (const row of decoded.rows) assert.deepEqual(row.vector, buildVector(row.metadata));
  }
});

test('decodePack 拒绝额外文件、重复路径、穿越路径、链接和不支持的压缩', () => {
  const fixture = makePackFixture();
  const cases = [
    {
      name: 'extra',
      zip: makeZip([...fixture.entries, { name: 'README.txt', data: Buffer.from('no') }]),
      code: 'pack_entry_path_invalid',
    },
    {
      name: 'traversal',
      zip: makeZip([...fixture.entries, { name: 'images/../evil.png', data: images.png }]),
      code: 'pack_entry_path_invalid',
    },
    {
      name: 'trailing-newline',
      zip: makeZip([...fixture.entries, { name: 'images/extra.png\n', data: images.png }]),
      code: 'pack_entry_path_invalid',
    },
    {
      name: 'duplicate',
      zip: makeZip([...fixture.entries, { name: 'images/001.png', data: images.png }]),
      code: 'pack_entry_duplicate',
    },
    {
      name: 'symlink',
      zip: makeZip(fixture.entries.map(entry => entry.name === 'images/001.png'
        ? { ...entry, externalAttributes: 0o120777 * 0x10000 }
        : entry)),
      code: 'pack_entry_type_invalid',
    },
    {
      name: 'compression',
      zip: makeZip(fixture.entries.map(entry => entry.name === 'images/001.png'
        ? { ...entry, method: 12 }
        : entry)),
      code: 'pack_compression_unsupported',
    },
  ];
  for (const item of cases) {
    assert.throws(() => decodePack(item.zip), error => {
      assert.ok(error instanceof StickerPackError);
      assert.equal(error.code, item.code, item.name);
      return true;
    });
  }
});

test('JSON 拒绝任意层级的重复键和语义元数据 source 漂移', () => {
  const fixture = makePackFixture();
  const manifestText = JSON.stringify(fixture.manifest);
  const duplicateManifest = manifestText.replace(
    '"id":"happy-pack"',
    '"id":"happy-pack","id":"happy-pack"',
  );
  assert.throws(() => decodePack(makeZip(replaceEntry(fixture.entries, 'manifest.json', duplicateManifest))),
    error => error.code === 'pack_json_duplicate_key');

  const firstHash = sha(images.png);
  const metadataText = JSON.stringify(fixture.semantics[firstHash]);
  const duplicateSemantics = `{"${firstHash}":${metadataText},"${firstHash}":${metadataText}}`;
  assert.throws(() => decodePack(makeZip(replaceEntry(
    fixture.entries,
    'semantics.json',
    duplicateSemantics,
  ))), error => error.code === 'pack_json_duplicate_key');

  const wrongSource = makePackFixture();
  wrongSource.semantics[firstHash] = { ...wrongSource.semantics[firstHash], source: 'official' };
  assert.throws(() => decodePack(makeZip(replaceEntry(
    wrongSource.entries,
    'semantics.json',
    JSON.stringify(wrongSource.semantics),
  ))), error => error.code === 'pack_schema_invalid');
});

test('decodePack 校验图片真实类型、清单哈希和清单文件集合', () => {
  const typeFixture = makePackFixture();
  const renamed = typeFixture.entries.map(entry => entry.name === 'images/001.png'
    ? { ...entry, name: 'images/001.gif' }
    : entry);
  typeFixture.manifest.files[0].file = 'images/001.gif';
  const typeEntries = replaceEntry(renamed, 'manifest.json', JSON.stringify(typeFixture.manifest));
  assert.throws(() => decodePack(makeZip(typeEntries)), error => error.code === 'pack_image_type_mismatch');

  const badHash = makePackFixture();
  const actualHash = sha(images.png);
  const wrongHash = '0'.repeat(64);
  badHash.manifest.files[0].sha256 = wrongHash;
  badHash.semantics[wrongHash] = badHash.semantics[actualHash];
  delete badHash.semantics[actualHash];
  let hashEntries = replaceEntry(badHash.entries, 'manifest.json', JSON.stringify(badHash.manifest));
  hashEntries = replaceEntry(hashEntries, 'semantics.json', JSON.stringify(badHash.semantics));
  hashEntries = hashEntries.filter(entry => entry.name !== 'vectors.json');
  assert.throws(() => decodePack(makeZip(hashEntries)), error => error.code === 'pack_hash_mismatch');

  const badImage = makePackFixture({
    rows: [{
      file: 'images/001.png',
      bytes: Buffer.from('not an image'),
      metadata: metadata('无效图片'),
    }],
  });
  assert.throws(() => decodePack(makeZip(badImage.entries)), error => error.code === 'pack_image_invalid');
});

test('encodePack 严格校验输入范围与元数据', () => {
  const validRows = [{ bytes: images.gif, metadata: metadata('挥手') }];
  for (const override of [
    { id: 'Bad_Id' },
    { id: 'good-id\n' },
    { name: '' },
    { author: 'a'.repeat(65) },
    { category: '../evil' },
    { category: '日常\n' },
    { description: 'a'.repeat(501) },
    { license: '' },
  ]) {
    assert.throws(() => encodePack({ ...baseInfo, ...override }, validRows), StickerPackError);
  }
  assert.throws(() => encodePack(baseInfo, []), StickerPackError);
  assert.throws(() => encodePack(baseInfo, [{
    bytes: Buffer.from('not an image'),
    metadata: metadata('错误'),
  }]), error => error.code === 'pack_image_invalid');
  assert.throws(() => encodePack(baseInfo, [{
    bytes: images.gif,
    metadata: { source: 'pack' },
  }]), error => error.code === 'pack_schema_invalid');
});

test('限制单图、数量、JSON 和解压总量', () => {
  assert.throws(() => encodePack(baseInfo, [{
    bytes: makeWebp(1, 4 * 1024 * 1024 + 1),
    metadata: metadata('过大'),
  }]), error => error.code === 'pack_image_too_large');

  const overCount = Array.from({ length: 201 }, (_, index) => ({
    bytes: makeWebp(index + 1, 24),
    metadata: metadata('图片 ' + index),
  }));
  assert.throws(() => encodePack(baseInfo, overCount), error => error.code === 'pack_image_count_invalid');

  const tooLargePackage = Array.from({ length: 4 }, (_, index) => ({
    bytes: makeWebp(index + 1, 4 * 1024 * 1024),
    metadata: metadata('大图 ' + index),
  }));
  assert.throws(() => encodePack(baseInfo, tooLargePackage), error => error.code === 'pack_size_exceeded');

  const fixture = makePackFixture();
  const oversizedJson = Buffer.alloc(2 * 1024 * 1024 + 1, 0x20);
  assert.throws(() => decodePack(makeZip(replaceEntry(
    fixture.entries,
    'semantics.json',
    oversizedJson,
  ))), error => error.code === 'pack_json_too_large');

  const manyLarge = Array.from({ length: 9 }, (_, index) => ({
    file: `images/${String(index + 1).padStart(3, '0')}.webp`,
    bytes: makeWebp(index + 1, 4 * 1024 * 1024),
    metadata: metadata('总量 ' + index),
  }));
  assert.throws(() => decodePack(makeZip(makePackFixture({ rows: manyLarge }).entries)),
    error => error.code === 'pack_size_exceeded');
});

test('超过 16 MiB 的包在读取任何目录前被拒绝', () => {
  const tooLarge = Buffer.alloc(16 * 1024 * 1024 + 1);
  assert.throws(() => decodePack(tooLarge), error => error.code === 'pack_size_exceeded');
});
