'use strict';

const crypto = require('node:crypto');
const fs = require('node:fs');
const fsp = require('node:fs').promises;
const path = require('node:path');
const stickers = require('./stickers');
const { StickerPacks } = require('./stickerPacks');
const { replaceFileAtomicSync } = require('../infra/atomicFile');
const { resolveRuntimePaths } = require('../infra/platform');
const { buildVector } = require('../core/stickerVectors');

const INDEX_VERSION = 1;
const ANNOTATION_VERSION = 1;
const SCAN_INTERVAL_MS = 120_000;
const WATCH_DEBOUNCE_MS = 900;
const HASH_CONCURRENCY = 4;
const TERM_LIMIT = 16;
const TERM_LENGTH = 56;
const SOURCES = new Set(['official', 'manual', 'ai', 'pending', 'pack']);
const ARRAY_FIELDS = Object.freeze([
  'visibleText',
  'emotion',
  'intent',
  'tone',
  'action',
  'useWhen',
  'avoidWhen',
  'keywords',
]);

const annotationStores = new Map();
const indexes = new Map();

function clean(value, max = 320) {
  return typeof value === 'string'
    ? value.replace(/[\u0000-\u001f\u007f\u2028\u2029\u202a-\u202e\u2066-\u2069]/g, ' ')
      .replace(/\s+/g, ' ')
      .trim()
      .slice(0, max)
    : '';
}

function terms(value) {
  if (!Array.isArray(value)) return [];
  return [...new Set(value.map(item => clean(item, TERM_LENGTH)).filter(Boolean))].slice(0, TERM_LIMIT);
}

function normalize(raw = {}, sourceOverride = '') {
  const value = raw && typeof raw === 'object' && !Array.isArray(raw) ? raw : {};
  const source = sourceOverride || value.source;
  const rawIntensity = Number(value.intensity);
  const intensity = Number.isFinite(rawIntensity)
    ? Math.max(1, Math.min(5, Math.trunc(rawIntensity)))
    : 3;
  return {
    summary: clean(value.summary, 240),
    meaning: clean(value.meaning, 480),
    visibleText: terms(value.visibleText),
    emotion: terms(value.emotion),
    intent: terms(value.intent),
    tone: terms(value.tone),
    action: terms(value.action),
    useWhen: terms(value.useWhen),
    avoidWhen: terms(value.avoidWhen),
    keywords: terms(value.keywords),
    intensity,
    enabled: value.enabled !== false,
    source: SOURCES.has(source) ? source : 'pending',
  };
}

function pendingMetadata() {
  return normalize({ source: 'pending' });
}

function hasMeaning(metadata) {
  if (!metadata || metadata.source === 'pending') return false;
  return Boolean(clean(metadata.summary) || clean(metadata.meaning));
}

function safeHash(value) {
  return /^[a-f0-9]{64}$/.test(String(value || '')) ? String(value) : '';
}

function readJson(file) {
  try {
    return {
      ok: true,
      exists: true,
      value: JSON.parse(String(fs.readFileSync(file, 'utf8')).replace(/^\uFEFF/, '')),
    };
  } catch (err) {
    return {
      ok: err && err.code === 'ENOENT',
      exists: !err || err.code !== 'ENOENT',
      value: null,
      error: err,
    };
  }
}

function officialEntries(raw) {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return new Map();
  const out = new Map();
  for (const [value, metadata] of Object.entries(raw)) {
    const hash = safeHash(value);
    if (!hash || !metadata || typeof metadata !== 'object' || Array.isArray(metadata)) continue;
    out.set(hash, normalize({ ...metadata, source: 'official' }, 'official'));
  }
  return out;
}

function canonicalDir(dir) {
  const absolute = path.resolve(dir);
  return process.platform === 'win32' ? absolute.toLowerCase() : absolute;
}

function libraryKey(dir) {
  return crypto.createHash('sha256').update(canonicalDir(dir)).digest('hex').slice(0, 24);
}

function annotationStore(file) {
  const key = canonicalDir(file);
  let store = annotationStores.get(key);
  if (store) return store;
  store = {
    file,
    loaded: false,
    corrupt: false,
    values: new Map(),
    mtimeMs: 0,
    revision: 0,
  };
  annotationStores.set(key, store);
  return store;
}

function loadAnnotationStore(store, { reload = false } = {}) {
  let stat = null;
  try {
    stat = fs.statSync(store.file);
  } catch (err) {
    if (err.code !== 'ENOENT') {
      store.corrupt = true;
      store.loaded = true;
      return store;
    }
  }
  if (!stat) {
    if (reload || !store.loaded) {
      store.loaded = true;
      store.corrupt = false;
      store.values = new Map();
      store.mtimeMs = 0;
      store.revision += 1;
    }
    return store;
  }
  if (!reload && store.loaded && store.mtimeMs === stat.mtimeMs) return store;

  const parsed = readJson(store.file);
  const annotations = parsed.value && parsed.value.version === ANNOTATION_VERSION
    && parsed.value.annotations && typeof parsed.value.annotations === 'object'
    && !Array.isArray(parsed.value.annotations)
    ? parsed.value.annotations
    : null;
  store.loaded = true;
  store.mtimeMs = stat.mtimeMs;
  if (!parsed.ok || !annotations) {
    // 损坏文件会被冻结在这里。后续保存必须拒绝，不能拿空内存覆盖用户标注。
    store.corrupt = true;
    return store;
  }
  const values = new Map();
  for (const [rawHash, metadata] of Object.entries(annotations)) {
    const hash = safeHash(rawHash);
    if (!hash || !metadata || typeof metadata !== 'object' || Array.isArray(metadata)) continue;
    const normalized = normalize(metadata);
    if (normalized.source !== 'official') values.set(hash, normalized);
  }
  store.corrupt = false;
  store.values = values;
  store.revision += 1;
  return store;
}

function metadataFingerprint(metadata) {
  return JSON.stringify(normalize(metadata));
}

function initialCategories(config, root) {
  const map = new Map();
  const add = (label, emotion) => {
    const cleanLabel = stickers.cleanCategoryLabel(label);
    if (cleanLabel) map.set(cleanLabel, { emotion, label: stickers.EMOTIONS[emotion] || cleanLabel });
  };
  for (const [emotion, label] of Object.entries(stickers.EMOTIONS)) {
    add(label, emotion);
    for (const alias of stickers.categoryFolders(emotion)) add(alias, emotion);
  }
  for (const item of stickers.readExtraCategories(config, root)) {
    const label = stickers.cleanCategoryLabel(item && item.label);
    const emotion = stickers.extraKey(label);
    if (label && !label.startsWith('.') && emotion) add(label, emotion);
  }
  return map;
}

class StickerIndex {
  constructor(config) {
    this.config = config;
    this.root = path.resolve(config.root || process.cwd());
    this.dir = stickers.stickerDir(config, this.root);
    const dataDir = config.paths && config.paths.dataDir
      ? path.resolve(config.paths.dataDir)
      : resolveRuntimePaths(this.root, config.env || process.env).dataDir;
    this.dataDir = path.resolve(dataDir);
    this.semanticDir = path.join(this.dataDir, 'sticker-semantics');
    this.annotationsFile = path.join(this.semanticDir, 'annotations.json');
    this.libraryKey = libraryKey(this.dir);
    this.cacheDir = path.join(this.semanticDir, 'libraries', this.libraryKey);
    this.cacheFile = path.join(this.cacheDir, 'cache.json');
    // 兼容旧的测试和诊断字段名，指向每个图库自己的易失缓存。
    this.indexFile = this.cacheFile;
    this.officialFile = path.join(__dirname, 'stickerDescriptions.json');

    this.recordMap = new Map();
    this.cachedRecords = new Map();
    this.rejected = new Map();
    this.vectors = new Map();
    this.official = new Map();
    this.categories = new Map();
    this.rowCache = null;
    this.rowCacheRevision = -1;
    this.refreshing = null;
    this.started = false;
    this.watchers = new Set();
    this.timer = null;
    this.debounce = null;
    this.readOnly = config.readOnly === true || config.offline === true
      || (config.features && config.features.stickers === false);

    this.packs = new StickerPacks(this.dataDir, this.readOnly);
    this._loadOfficial();
    this._loadCache();
    this._refreshCategories();
    loadAnnotationStore(this._annotationStore());
  }

  _annotationStore() {
    return annotationStore(this.annotationsFile);
  }

  _syncAnnotations(reload = false) {
    return loadAnnotationStore(this._annotationStore(), { reload });
  }

  _loadOfficial() {
    const parsed = readJson(this.officialFile);
    this.official = officialEntries(parsed.value);
  }

  _loadCache() {
    const parsed = readJson(this.cacheFile);
    const value = parsed.value;
    if (!value || value.version !== INDEX_VERSION || !value.records
      || typeof value.records !== 'object' || Array.isArray(value.records)) return;
    for (const [id, row] of Object.entries(value.records)) {
      if (!id || !row || typeof row !== 'object') continue;
      const hash = safeHash(row.hash);
      if (!hash) continue;
      this.cachedRecords.set(id, {
        id,
        size: Math.max(0, Number(row.size) || 0),
        mtimeMs: Math.max(0, Math.round(Number(row.mtimeMs) || 0)),
        ctimeMs: Math.max(0, Math.round(Number(row.ctimeMs) || 0)),
        hash,
      });
    }
  }

  _refreshCategories() {
    const categories = initialCategories(this.config, this.root);
    try {
      const ignored = new Set(stickers.readIgnored(this.config, this.root));
      for (const entry of fs.readdirSync(this.dir, { withFileTypes: true })) {
        if (!entry.isDirectory() || entry.isSymbolicLink()) continue;
        const label = stickers.cleanCategoryLabel(entry.name);
        if (!label || label.startsWith('.') || label !== entry.name || ignored.has(label) || categories.has(label)) continue;
        categories.set(label, { emotion: stickers.extraKey(label), label });
      }
    } catch (err) {
      if (err.code !== 'ENOENT') throw err;
    }
    this.categories = categories;
  }

  _categoryFor(id) {
    const first = id.includes('/') ? id.split('/')[0] : '';
    if (!first) return { emotion: 'happy', label: stickers.EMOTIONS.happy };
    return this.categories.get(first) || { emotion: '', label: '' };
  }

  _metadataFor(hash, annotations, supplied) {
    const local = annotations.values.get(hash);
    if (local && local.source !== 'pending') return local;
    const base = supplied || this.official.get(hash) || pendingMetadata();
    return local ? { ...base, enabled: local.enabled, keywords: [...new Set([...(base.keywords || []), ...local.keywords])] } : base;
  }

  _vectorFor(hash, metadata) {
    const fingerprint = metadataFingerprint(metadata);
    const current = this.vectors.get(hash);
    if (current && current.fingerprint === fingerprint) return current.vector;
    const vector = buildVector(metadata);
    this.vectors.set(hash, { fingerprint, vector });
    return vector;
  }

  _row(id, record, annotations) {
    const file = path.join(this.dir, ...id.split('/'));
    const category = this._categoryFor(id);
    if (!category.emotion) return null;
    const metadata = this._metadataFor(record.hash, annotations);
    return {
      id,
      name: path.basename(file),
      path: file,
      version: Math.round(record.mtimeMs),
      emotion: category.emotion,
      label: category.label,
      hash: record.hash,
      metadata,
      vector: this._vectorFor(record.hash, metadata),
    };
  }

  items() {
    const annotations = this._annotationStore();
    if (this.rowCache && this.rowCacheRevision === annotations.revision && this.packRevision === this.packs.revision) return this.rowCache;
    const rows = [];
    for (const [id, record] of this.recordMap) {
      const row = this._row(id, record, annotations);
      if (row) rows.push(row);
    }
    rows.sort((a, b) => a.id.localeCompare(b.id, 'zh-CN'));
    this.packRows = [];
    for (const pack of this.packs.entries.values()) {
      for (const item of pack.rows) {
        const metadata = this._metadataFor(item.hash, annotations, item.metadata);
        const row = { ...item, metadata, vector: metadata === item.metadata ? item.vector : this._vectorFor(item.hash, metadata) };
        this.packRows.push(row);
        if (pack.info.enabled) rows.push(row);
      }
    }
    this.packRevision = this.packs.revision;
    this.rowCache = rows;
    this.rowCacheRevision = annotations.revision;
    return rows;
  }

  packItem(emotion, id) {
    this.items();
    return this.packRows.find(row => row.emotion === emotion && row.id === id);
  }

  packGroups() {
    this.items();
    const groups = new Map();
    for (const { info } of this.packs.entries.values()) {
      if (!info.damaged) groups.set(info.id, { key: 'pack:' + info.id, packId: info.id, label: info.name,
        enabled: info.enabled, files: [], items: [], count: 0 });
    }
    for (const { vector, ...item } of this.packRows) {
      const group = groups.get(item.packId);
      group.items.push(item);
      group.files.push(item.name);
      group.count++;
    }
    return [...groups.values()];
  }

  stats() {
    const items = this.items();
    let understood = 0;
    let pending = 0;
    let disabled = 0;
    const bySource = { pack: 0, official: 0, manual: 0, ai: 0, pending: 0 };
    const byCategory = {};
    for (const item of items) {
      const source = SOURCES.has(item.metadata.source) ? item.metadata.source : 'pending';
      bySource[source] += 1;
      if (item.metadata.enabled === false) disabled += 1;
      else if (hasMeaning(item.metadata)) understood += 1;
      else pending += 1;
      byCategory[item.label] = (byCategory[item.label] || 0) + 1;
    }
    return { total: items.length, understood, pending, disabled, bySource, byCategory };
  }

  async _inspect(file) {
    const bytes = await fsp.readFile(file);
    if (!bytes.length || bytes.length > stickers.MAX_FILE_BYTES || !stickers.stickerImageBytes(bytes)) return null;
    return crypto.createHash('sha256').update(bytes).digest('hex');
  }

  async refresh({ force = false, readOnly = false } = {}) {
    if (this.refreshing) return this.refreshing;
    const effectiveReadOnly = readOnly || this.readOnly;
    this.refreshing = (async () => {
      await this.packs.refresh(force);
      this._refreshCategories();
      const files = await stickers.listImagesAsync(this.dir, { recursive: false });
      for (const folder of this.categories.keys()) {
        files.push(...await stickers.listImagesAsync(path.join(this.dir, folder), {
          root: this.dir, recursive: false,
        }));
      }
      const previousById = this.recordMap.size ? this.recordMap : this.cachedRecords;
      const next = new Map();
      const queue = [];
      const nextRejected = new Map();
      for (const file of files) {
        const id = path.relative(this.dir, file).split(path.sep).join('/');
        let stat;
        try {
          stat = await fsp.lstat(file);
        } catch {
          continue;
        }
        if (!stat.isFile() || stat.size <= 0 || stat.size > stickers.MAX_FILE_BYTES) continue;
        const mtimeMs = Math.round(stat.mtimeMs);
        const ctimeMs = Math.round(stat.ctimeMs);
        const rejected = this.rejected.get(id);
        if (!force && rejected && rejected.size === stat.size
          && rejected.mtimeMs === mtimeMs && rejected.ctimeMs === ctimeMs) {
          nextRejected.set(id, rejected);
          continue;
        }
        const previous = previousById.get(id);
        if (!force && previous && previous.size === stat.size
          && previous.mtimeMs === mtimeMs && previous.ctimeMs === ctimeMs) {
          next.set(id, { ...previous });
          continue;
        }
        queue.push({ id, file, size: stat.size, mtimeMs, ctimeMs });
      }

      for (let offset = 0; offset < queue.length; offset += HASH_CONCURRENCY) {
        const batch = queue.slice(offset, offset + HASH_CONCURRENCY);
        await Promise.all(batch.map(async row => {
          try {
            const hash = await this._inspect(row.file);
            if (!hash) {
              nextRejected.set(row.id, {
                size: row.size,
                mtimeMs: row.mtimeMs,
                ctimeMs: row.ctimeMs,
              });
              return;
            }
            next.set(row.id, {
              id: row.id,
              size: row.size,
              mtimeMs: row.mtimeMs,
              ctimeMs: row.ctimeMs,
              hash,
            });
          } catch {
            // 正在复制或已经删除的文件留给下一次增量扫描。
          }
        }));
        await new Promise(resolve => setImmediate(resolve));
      }

      const active = new Set([...next.values()].map(row => row.hash));
      for (const hash of this.vectors.keys()) if (!active.has(hash)) this.vectors.delete(hash);
      this.cachedRecords.clear();
      this.recordMap = next;
      this.rejected = nextRejected;
      this.rowCache = null;
      loadAnnotationStore(this._annotationStore(), { reload: true });
      if (!effectiveReadOnly) this._saveCache();
      return this.stats();
    })().finally(() => {
      this.refreshing = null;
      if (this.started) this._installWatchers();
    });
    return this.refreshing;
  }

  _saveCache() {
    if (this.readOnly) return;
    const records = {};
    for (const id of [...this.recordMap.keys()].sort()) records[id] = this.recordMap.get(id);
    const contents = JSON.stringify({
      version: INDEX_VERSION,
      library: { dir: this.dir, key: this.libraryKey },
      records,
    }, null, 2) + '\n';
    try {
      if (fs.readFileSync(this.cacheFile, 'utf8') === contents) return false;
    } catch {
      // 首次建缓存或旧缓存不可读时继续原子替换。
    }
    fs.mkdirSync(this.cacheDir, { recursive: true });
    replaceFileAtomicSync(this.cacheFile, contents);
    return true;
  }

  save(hash, metadata) {
    hash = safeHash(hash);
    if (!hash) throw Object.assign(new Error('图片内容指纹无效'), { statusCode: 400 });
    if (this.readOnly) {
      throw Object.assign(new Error('当前是只读或离线模式，不能写入表情标注'), { statusCode: 403 });
    }
    const store = this._syncAnnotations(true);
    if (store.corrupt) {
      throw Object.assign(new Error('表情标注文件已损坏，已保护原文件并拒绝覆盖'), {
        code: 'sticker_annotations_corrupt',
        statusCode: 409,
      });
    }
    const next = new Map(store.values);
    if (metadata == null) {
      next.delete(hash);
    } else {
      const normalized = normalize(metadata);
      if (!normalized.summary && !normalized.meaning) normalized.source = 'pending';
      else if (normalized.source !== 'ai') normalized.source = 'manual';
      const current = next.get(hash);
      if (current && current.source === 'manual' && normalized.source === 'ai') return current;
      next.set(hash, normalized);
    }
    const annotations = {};
    for (const [key, value] of next) annotations[key] = value;
    fs.mkdirSync(this.semanticDir, { recursive: true });
    replaceFileAtomicSync(this.annotationsFile, JSON.stringify({
      version: ANNOTATION_VERSION,
      updatedAt: new Date().toISOString(),
      annotations,
    }, null, 2) + '\n');
    store.values = next;
    store.revision += 1;
    store.corrupt = false;
    store.loaded = true;
    try {
      store.mtimeMs = fs.statSync(this.annotationsFile).mtimeMs;
    } catch {
      store.mtimeMs = 0;
    }
    this.vectors.delete(hash);
    this.rowCache = null;
    return this._metadataFor(hash, store);
  }

  _scheduleRefresh(wait = WATCH_DEBOUNCE_MS) {
    clearTimeout(this.debounce);
    this.debounce = setTimeout(() => {
      this.debounce = null;
      if (!this.started) return;
      this.refresh().catch(() => {});
    }, wait);
    if (this.debounce.unref) this.debounce.unref();
  }

  _watch(file) {
    let watcher;
    try {
      watcher = fs.watch(file, { recursive: false }, () => this._scheduleRefresh());
    } catch {
      return false;
    }
    this.watchers.add(watcher);
    if (watcher.unref) watcher.unref();
    watcher.on('error', () => {
      this.watchers.delete(watcher);
      try { watcher.close(); } catch { /* ignore */ }
    });
    return true;
  }

  _installWatchers() {
    for (const watcher of this.watchers) {
      try { watcher.close(); } catch { /* ignore */ }
    }
    this.watchers.clear();
    if (!this._watch(this.dir)) return;
    try {
      for (const entry of fs.readdirSync(this.dir, { withFileTypes: true })) {
        if (this.categories.has(entry.name) && entry.isDirectory() && !entry.isSymbolicLink()) this._watch(path.join(this.dir, entry.name));
      }
    } catch {
      // 图库当前不存在时，只保留轮询；目录出现后由轮询重新挂监听。
    }
  }

  start() {
    if (this.started) return;
    this.started = true;
    this._installWatchers();
    if (!this.rowCache) this._scheduleRefresh(0);
    this.timer = setInterval(() => {
      this.refresh().catch(() => {});
    }, SCAN_INTERVAL_MS);
    if (this.timer.unref) this.timer.unref();
  }

  stop() {
    this.started = false;
    clearTimeout(this.debounce);
    clearInterval(this.timer);
    this.debounce = null;
    this.timer = null;
    for (const watcher of this.watchers) {
      try { watcher.close(); } catch { /* ignore */ }
    }
    this.watchers.clear();
  }
}

function forConfig(config) {
  const safeConfig = config || {};
  const root = path.resolve(safeConfig.root || process.cwd());
  const dir = stickers.stickerDir(safeConfig, root);
  const dataDir = safeConfig.paths && safeConfig.paths.dataDir
    ? path.resolve(safeConfig.paths.dataDir)
    : resolveRuntimePaths(root, safeConfig.env || process.env).dataDir;
  const readOnly = safeConfig.readOnly === true || safeConfig.offline === true || safeConfig.features?.stickers === false;
  const key = [canonicalDir(root), canonicalDir(dir), canonicalDir(dataDir), readOnly].join('\u0000');
  if (!indexes.has(key)) indexes.set(key, new StickerIndex({ ...safeConfig, root }));
  return indexes.get(key);
}

function resetIndexes() {
  for (const index of indexes.values()) index.stop();
  indexes.clear();
  annotationStores.clear();
}

module.exports = {
  ANNOTATION_VERSION,
  ARRAY_FIELDS,
  INDEX_VERSION,
  StickerIndex,
  forConfig,
  hasMeaning,
  normalize,
  officialEntries,
  pendingMetadata,
  resetIndexes,
};
