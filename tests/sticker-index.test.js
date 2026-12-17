'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { EventEmitter } = require('node:events');
const { setTimeout: delay } = require('node:timers/promises');
const stickers = require('../src/adapters/stickers');
const {
  ANNOTATION_VERSION,
  StickerIndex,
  forConfig,
  normalize,
  officialEntries,
  resetIndexes,
} = require('../src/adapters/stickerIndex');

const GIF = Buffer.from('R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==', 'base64');
const HASH = crypto.createHash('sha256').update(GIF).digest('hex');
const CHANGED = Buffer.from(GIF);
CHANGED[13] ^= 1;

function workspace(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-index-'));
  const dataDir = path.join(root, 'persistent');
  t.after(() => {
    resetIndexes();
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 });
  });
  const config = (name = 'stickers') => ({
    root,
    paths: { dataDir },
    env: {},
    features: { stickers: true },
    sticker: { dir: `data/${name}` },
  });
  const put = (cfg, id, bytes = GIF) => {
    const dir = stickers.stickerDir(cfg, root);
    const file = path.join(dir, id);
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, bytes);
    return file;
  };
  return { root, dataDir, config, put };
}

async function until(check) {
  for (let i = 0; i < 160; i++) {
    if (check()) return;
    await delay(25);
  }
  assert.fail('timed out waiting for index refresh');
}

test('normalize keeps only the metadata contract and limits values', () => {
  const empty = {
    summary: '',
    meaning: '',
    visibleText: [],
    emotion: [],
    intent: [],
    tone: [],
    action: [],
    useWhen: [],
    avoidWhen: [],
    keywords: [],
    intensity: 3,
    enabled: true,
    source: 'pending',
  };
  assert.deepEqual(normalize(null), empty);
  assert.deepEqual(normalize({
    summary: ' 鼓脸\n 生气 ',
    meaning: '假装闹脾气',
    visibleText: [' 哼 ', '哼', 7, null],
    emotion: ['赌气', ''],
    intensity: 9,
    enabled: false,
    source: 'manual',
    ignored: 'not persisted',
  }), {
    ...empty,
    summary: '鼓脸 生气',
    meaning: '假装闹脾气',
    visibleText: ['哼'],
    emotion: ['赌气'],
    intensity: 5,
    enabled: false,
    source: 'manual',
  });
  assert.equal(normalize({ intensity: 0 }).intensity, 1);
  assert.equal(normalize({ intensity: 2.9 }).intensity, 2);
  assert.equal(normalize({ intensity: 'nan' }).intensity, 3);
  assert.equal(normalize({ source: 'user' }).source, 'pending');
});

test('official data comes only from stickerDescriptions hash-to-object entries', () => {
  const descriptions = require('../src/adapters/stickerDescriptions.json');
  assert.equal(Object.keys(descriptions).length, 43);
  const official = officialEntries(descriptions);
  assert.equal(official.size, 43);
  const known = official.get('14e77ef7f247ceb264f0c4853c0906621a82efa763034e325b78f4536505ef66');
  assert.equal(known.source, 'official');
  assert.match(known.meaning, /夸奖|祝贺/);
  assert.deepEqual(known.visibleText, ['太棒了！']);
  assert.equal(officialEntries({ [HASH]: '不收字符串推断' }).size, 0);
});

test('cache is isolated by gallery under dataDir while annotations are shared by hash', async t => {
  const { root, dataDir, config, put } = workspace(t);
  const firstConfig = config('first');
  const secondConfig = config('second');
  const first = forConfig(firstConfig);
  const second = forConfig(secondConfig);
  assert.equal(forConfig(firstConfig), first);
  put(firstConfig, '开心/a.gif');
  put(firstConfig, '傲娇/copy.gif');
  put(secondConfig, '开心/b.gif');

  await first.refresh();
  await second.refresh();
  assert.ok(first.cacheFile.startsWith(path.join(dataDir, 'sticker-semantics', 'libraries')));
  assert.ok(second.cacheFile.startsWith(path.join(dataDir, 'sticker-semantics', 'libraries')));
  assert.notEqual(path.dirname(first.cacheFile), path.dirname(second.cacheFile));
  assert.equal(first.annotationsFile, second.annotationsFile);
  assert.equal(fs.existsSync(path.join(root, 'data', 'sticker-semantics')), false);

  const duplicates = first.items().filter(row => row.hash === HASH);
  assert.equal(duplicates.length, 2);
  assert.equal(duplicates[0].vector, duplicates[1].vector, 'same hash builds one vector');

  first.save(HASH, { source: 'manual', meaning: '握手' });
  assert.equal(second.items()[0].metadata.meaning, '握手');
  first.save(HASH, { source: 'ai', meaning: '后到的 AI 不能覆盖' });
  assert.equal(first.items()[0].metadata.source, 'manual');
  assert.equal(first.items()[0].metadata.meaning, '握手');

  const annotations = JSON.parse(fs.readFileSync(first.annotationsFile, 'utf8'));
  assert.equal(annotations.version, ANNOTATION_VERSION);
  assert.equal(annotations.annotations[HASH].meaning, '握手');
  assert.equal(JSON.parse(fs.readFileSync(first.cacheFile, 'utf8')).annotations, undefined);
});

test('corrupt annotations are frozen and never replaced with empty data', async t => {
  const { dataDir, config, put } = workspace(t);
  const cfg = config();
  put(cfg, '开心/a.gif');
  const annotationsFile = path.join(dataDir, 'sticker-semantics', 'annotations.json');
  fs.mkdirSync(path.dirname(annotationsFile), { recursive: true });
  const corrupt = Buffer.from('{"version":1,"annotations":');
  fs.writeFileSync(annotationsFile, corrupt);
  const index = new StickerIndex(cfg);
  await index.refresh();
  assert.throws(() => index.save(HASH, { meaning: '不应覆盖' }), /损坏|拒绝覆盖/);
  assert.deepEqual(fs.readFileSync(annotationsFile), corrupt);
  assert.equal(index.items()[0].metadata.source, 'pending');
});

test('read-only and offline refresh can read annotations without creating cache', async t => {
  const { dataDir, config, put } = workspace(t);
  const writableConfig = config();
  put(writableConfig, '开心/a.gif');
  const writable = new StickerIndex(writableConfig);
  await writable.refresh();
  writable.save(HASH, { source: 'manual', meaning: '已保存' });

  const offline = new StickerIndex({ ...writableConfig, readOnly: true });
  await offline.refresh();
  assert.equal(offline.items()[0].metadata.meaning, '已保存');
  assert.throws(() => offline.save(HASH, { meaning: '不能写' }), /只读|离线/);

  const emptyConfig = config('empty');
  put(emptyConfig, '开心/a.gif');
  const empty = new StickerIndex({ ...emptyConfig, features: { stickers: false } });
  await empty.refresh();
  assert.equal(empty.items().length, 1);
  const emptyStorage = path.join(dataDir, 'sticker-semantics', 'libraries', empty.libraryKey);
  assert.equal(fs.existsSync(emptyStorage), false);
});

test('incremental refresh reuses unchanged hashes, follows rename and removes stale files', async t => {
  const { config, put } = workspace(t);
  const cfg = config();
  const index = new StickerIndex(cfg);
  const file = put(cfg, '开心/a.gif');
  put(cfg, '开心/broken.png', Buffer.from('bad'));
  await index.refresh();
  assert.equal(index.items().length, 1);
  assert.equal(index.items()[0].hash, HASH);
  index.save(HASH, { source: 'manual', meaning: '保留含义' });

  const inspect = t.mock.method(index, '_inspect');
  await index.refresh();
  assert.equal(inspect.mock.callCount(), 0);
  assert.equal(index.items()[0].metadata.meaning, '保留含义');

  const renamed = path.join(path.dirname(file), 'renamed.gif');
  fs.renameSync(file, renamed);
  await index.refresh();
  assert.deepEqual(index.items().map(row => row.id), ['开心/renamed.gif']);
  assert.equal(index.items()[0].metadata.meaning, '保留含义');

  const beforeRewrite = fs.statSync(renamed);
  await delay(25);
  fs.writeFileSync(renamed, CHANGED);
  fs.utimesSync(renamed, beforeRewrite.atime, beforeRewrite.mtime);
  const afterRewrite = fs.statSync(renamed);
  assert.equal(afterRewrite.size, beforeRewrite.size);
  assert.equal(Math.round(afterRewrite.mtimeMs), Math.round(beforeRewrite.mtimeMs));
  assert.notEqual(Math.round(afterRewrite.ctimeMs), Math.round(beforeRewrite.ctimeMs));
  await index.refresh();
  assert.notEqual(index.items()[0].hash, HASH);
  assert.equal(index.items()[0].metadata.source, 'pending');
  fs.unlinkSync(renamed);
  await index.refresh();
  assert.deepEqual(index.items(), []);
});

test('cache file is not rewritten when records are unchanged', async t => {
  const { config, put } = workspace(t);
  const cfg = config();
  const index = new StickerIndex(cfg);
  put(cfg, '开心/a.gif');
  await index.refresh();
  await index.refresh();
  const before = fs.statSync(index.cacheFile);
  await delay(25);
  await index.refresh();
  const after = fs.statSync(index.cacheFile);
  assert.equal(after.mtimeMs, before.mtimeMs);
  assert.equal(after.size, before.size);
});

test('items is memory-only and a failed atomic write leaves both disk and memory untouched', async t => {
  const { config, put } = workspace(t);
  const cfg = config();
  const index = new StickerIndex(cfg);
  put(cfg, '开心/a.gif');
  await index.refresh();
  index.save(HASH, { source: 'manual', meaning: '旧值' });
  const previous = fs.readFileSync(index.cacheFile);
  const annotationDisk = fs.readFileSync(index.annotationsFile);

  const read = t.mock.method(fs, 'readFileSync');
  const lstat = t.mock.method(fs, 'lstatSync');
  assert.equal(index.items()[0].metadata.meaning, '旧值');
  assert.equal(read.mock.callCount() + lstat.mock.callCount(), 0);
  read.mock.restore();
  lstat.mock.restore();

  t.mock.method(fs, 'renameSync', (from, to) => {
    if (to === index.annotationsFile) throw new Error('synthetic annotation write failure');
    return fs.renameSync(from, to);
  });
  assert.throws(() => index.save(HASH, { source: 'manual', meaning: '新值' }), /synthetic/);
  assert.equal(index.items()[0].metadata.meaning, '旧值');
  assert.deepEqual(fs.readFileSync(index.annotationsFile), annotationDisk);
  assert.deepEqual(fs.readFileSync(index.cacheFile), previous);
});

test('category registry is read once per refresh, not once per image', async t => {
  const { config, put } = workspace(t);
  const cfg = config();
  for (let i = 0; i < 12; i++) put(cfg, `开心/${i}.gif`, CHANGED);
  const index = new StickerIndex(cfg);
  const original = fs.readFileSync;
  let registryReads = 0;
  t.mock.method(fs, 'readFileSync', function (file, ...args) {
    if (path.basename(String(file)) === 'sticker-categories.json') registryReads += 1;
    return original.call(this, file, ...args);
  });
  await index.refresh();
  assert.equal(registryReads, 1);
  assert.equal(index.items().length, 12);
  assert.equal(registryReads, 1);
});

test('watcher and timers are unrefed, initial refresh is async, and stop closes all handles', async t => {
  const { config, put } = workspace(t);
  const cfg = config();
  put(cfg, '开心/a.gif');
  const index = new StickerIndex(cfg);
  const watchers = [];
  const originalWatch = fs.watch;
  t.mock.method(fs, 'watch', function (file, options, listener) {
    const watcher = new EventEmitter();
    watcher.unrefs = 0;
    watcher.closed = false;
    watcher.unref = () => { watcher.unrefs += 1; };
    watcher.close = () => { watcher.closed = true; };
    watcher.file = String(file);
    watcher.options = options;
    watcher.listener = listener;
    watchers.push(watcher);
    return watcher;
  });
  t.after(() => {
    fs.watch = originalWatch;
  });
  index.start();
  assert.deepEqual(index.items(), []);
  await until(() => index.items().length === 1);
  assert.ok(watchers.length >= 2);
  assert.ok(watchers.every(watcher => watcher.unrefs === 1));
  assert.equal(index.timer.hasRef(), false, 'poll timer must not keep Node alive');
  index.stop();
  assert.ok(watchers.every(watcher => watcher.closed));
  assert.equal(index.watchers.size, 0);
  assert.equal(index.timer, null);
  assert.equal(index.debounce, null);
});

test('只收录图库根目录及可见一级分类，排除临时发件箱和嵌套目录', async t => {
  const { config, put } = workspace(t);
  const cfg = config();
  for (const id of ['root.gif', '自建/user.gif', '.plugin-outbox/temp.gif', '开心/子目录/deep.gif', '.private/quiet.gif']) put(cfg, id);
  const index = forConfig(cfg);
  await index.refresh();
  assert.deepEqual(index.items().map(row => row.id).sort(), ['root.gif', '自建/user.gif']);
  assert.equal(index.recordMap.size, 2);
});
