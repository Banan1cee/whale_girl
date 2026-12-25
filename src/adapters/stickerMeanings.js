'use strict';

const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const stickers = require('./stickers');
const { forConfig } = require('./stickerIndex');
const features = require('../infra/features');
const vectors = require('../core/stickerVectors');

const digest = bytes => crypto.createHash('sha256').update(bytes).digest('hex');

function clean(value) {
  // 图中文字可能恰好长得像控制标记。它只能作为单行资料出现。
  return typeof value === 'string' ? value.replace(/[\u0000-\u001f\u007f\u2028\u2029\u202a-\u202e\u2066-\u2069]/g, ' ')
    .replace(/[\[\]]/g, c => c === '[' ? '［' : '］').replace(/\(\(/g, '（（').replace(/\)\)/g, '））')
    .replace(/\s+/g, ' ').trim() : '';
}

function settings(config) {
  const mode = ['category', 'strict'].includes(config.sticker?.mode) ? config.sticker.mode : 'smart';
  return {
    mode,
    fallback: mode === 'smart' && config.sticker?.fallback === true,
    ensureSend: /^(1|true|on|yes)$/i.test(String(config.sticker?.ensureSend || '')),
    enabled: features.isOn(config, 'stickers'),
  };
}

function annotate(config, emotions) {
  const index = forConfig(config);
  const rows = new Map(index.items().map(item => [item.id, item]));
  emotions.push(...index.packGroups());
  for (const group of emotions) {
    for (const item of group.items) {
      const row = rows.get(item.id);
      if (row) Object.assign(item, { hash: row.hash, metadata: row.metadata });
    }
  }
}

function imageHash(file, dir) {
  try { return stickers.regularFile(file, dir) ? digest(fs.readFileSync(file)) : ''; }
  catch { return ''; }
}

function repeatRequest(text) {
  const compact = String(text || '').replace(/\s/g, '');
  if (!/图|表情|那张|这张|上一张/.test(compact)) return false;
  return /^(?:请|麻烦)?(?:给我|把)?(?:刚才|刚刚|上次|上面)?(?:的)?(?:那张|这张|上一张)?(?:表情包?|图片|图|动图)?(?:给我)?(?:再发|重发|再来|再给我发)(?:给我)?(?:一遍|一次|一张|一下|下)?(?:刚才|刚刚|上次)?(?:的)?(?:那张|这张)?(?:表情包?|图片|图)?[呀嘛呗吧啊吗~～！!。？?]*$/.test(compact);
}

function askingAboutImage(text) {
  if (/(?:发|来|要).{0,8}(?:写着|写有|配字是)/.test(text)) return false;
  return /(?:那张|这张|表情|图片|图上|配字|刚才发的|刚刚发的).{0,18}(?:写|字|意思|内容|英文|翻译|什么|啥|解释|为什么)|(?:解释|翻译|为什么发).{0,10}(?:图|表情)|^(?:上面|刚才|刚刚)?(?:写的|写了|写着)(?:什么|啥)/.test(text);
}

function choices(config, msg, events = [], context = '') {
  const text = msg.cleanText || msg.text || '';
  if (askingAboutImage(text) && !repeatRequest(text)) return [];
  const recent = events.filter(e => e.type === 'sticker' && e.status === 'confirmed');
  const items = forConfig(config).items().filter(item =>
    item.metadata.enabled !== false && item.metadata.source !== 'pending');
  let selected;
  if (repeatRequest(text)) {
    const last = recent.at(-1);
    const item = last?.imageHash && items.find(i => i.hash === last.imageHash && i.metadata.enabled !== false);
    selected = item && item.metadata.source !== 'pending' ? [item] : [];
  } else {
    selected = vectors.rank(items, text, { context, strict: settings(config).mode === 'strict', recent: recent.slice(-4).map(e => e.imageHash).filter(Boolean) });
  }
  return selected.slice(0, 3).map(({ id, hash, emotion, label, metadata }, i) =>
    ({ code: '图:' + (i + 1), id, hash, emotion, label, metadata }));
}

// 只有当轮命中的内容可以交给桥接。即使文件名没变，换图或禁用也要中止。
function resolve(config, code, choice) {
  if (!choice || code !== choice.code) return null;
  const row = forConfig(config).items().find(i => i.id === choice.id && i.hash === choice.hash && i.emotion === choice.emotion);
  if (!row || row.metadata.enabled === false || row.metadata.source === 'pending'
    || JSON.stringify(row.metadata) !== JSON.stringify(choice.metadata)) return null;
  const dir = stickers.stickerDir(config, config.root);
  if (row.packId) {
    try {
      return { path: forConfig(config).packs.stage(row, dir), emotion: row.emotion, fallbackFrom: '' };
    } catch {
      // Manually removed or replaced packages must not interrupt the text reply.
      return null;
    }
  }
  const file = stickers.resolveImage(dir, row.emotion, row.id);
  if (!file || imageHash(file, dir) !== row.hash) return null;
  return { path: file, emotion: row.emotion, fallbackFrom: '' };
}

function summary(meta) {
  if (!meta || meta.source === 'pending') return '';
  return [...new Set([meta.summary, meta.meaning, meta.tone?.slice(0, 3).join('、'),
    meta.visibleText?.length ? '配字 ' + meta.visibleText.join(' / ') : ''].filter(Boolean))]
    .map(v => clean(v).slice(0, 36)).join(' · ').slice(0, 105);
}

function snapshot(meta, hash) {
  if (!meta || meta.source === 'pending') return null;
  return {
    hash,
    summary: clean(meta.summary).slice(0, 240),
    meaning: clean(meta.meaning).slice(0, 480),
    visibleText: Array.isArray(meta.visibleText)
      ? meta.visibleText.map(value => clean(value).slice(0, 56)).slice(0, 16) : [],
    emotion: Array.isArray(meta.emotion)
      ? meta.emotion.map(value => clean(value).slice(0, 56)).slice(0, 16) : [],
    intent: Array.isArray(meta.intent)
      ? meta.intent.map(value => clean(value).slice(0, 56)).slice(0, 16) : [],
    tone: Array.isArray(meta.tone)
      ? meta.tone.map(value => clean(value).slice(0, 56)).slice(0, 16) : [],
  };
}

function lookup(config, file) {
  const dir = stickers.stickerDir(config, config.root);
  const id = path.relative(dir, file).split(path.sep).join('/');
  return forConfig(config).items().find(i => i.id === id);
}

module.exports = {
  askingAboutImage, annotate, choices, clean, digest, forConfig, imageHash, lookup, repeatRequest,
  resolve, settings, snapshot, summary,
};
