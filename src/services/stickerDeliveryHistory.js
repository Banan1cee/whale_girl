'use strict';

const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { replaceFileAtomicSync } = require('../infra/atomicFile');
const { describeError } = require('../infra/errors');
const { safeDirectory } = require('../adapters/stickers');

const DAY = 24 * 60 * 60 * 1000;
const ID = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/;
const hash = value => crypto.createHash('sha256').update(value).digest('hex');

// 只保存补发所需的原任务凭据。不能序列化 job 本身，其中有绝对路径、错误原文和图片描述。
function original(job, directory, finishedAt) {
  const delivery = job.delivery;
  const requested = job.chatUsername || '';
  const resolved = delivery?.resolvedId || '';
  const mismatch = resolved && requested && resolved !== requested && /^(?:wxid_|filehelper$)|@chatroom$/i.test(requested);
  const pack = job.emotion?.startsWith('pack:');
  const source = job.pluginId ? job.pluginCall === 'message.sendImage@1'
    ? job.emotion === 'x:plugin-image' ? 'plugin_file' : 'plugin_url'
    : 'plugin' : job.key ? 'chat' : 'manual';
  const relative = path.relative(directory, job.path);
  const plugin = job.pluginId ? {
    pluginId: job.pluginId, pluginHash: job.pluginHash, pluginEpoch: job.pluginEpoch,
    pluginAuthRevision: job.pluginAuthRevision, pluginCall: job.pluginCall, pluginCalls: job.pluginCalls,
  } : null;
  return {
    id: job.id, accountHash: hash(job.account), target: mismatch ? '' : resolved || requested,
    source, plugin, emotion: job.emotion, imageId: job.imageId || '',
    file: pack || path.isAbsolute(relative) || relative.startsWith('..') ? '' : relative, digest: job.contentHash || '',
    directoryHash: hash(directory), expiresAt: finishedAt + DAY,
  };
}

function receipt(job) {
  const d = job.delivery;
  if (!d) return null;
  return { phase: d.phase, reason: d.reason, attachmentStarted: d.attachmentStarted,
    submitAttempted: d.submitAttempted, draftMayRemain: d.draftMayRemain };
}

class StickerDeliveryHistory {
  constructor(config, now, logger) {
    this.dir = config.paths?.dataDir ? path.join(config.paths.dataDir, 'sticker-deliveries') : '';
    this.now = now;
    this.logger = logger;
    this.records = new Map();
    this.loaded = false;
    this.timer = null;
  }

  _warn(err, action) {
    this.logger?.warn?.('[sticker] stage=history ' + describeError({
      name: err.name || 'Error', code: err.code, detail: action,
    }));
  }

  load() {
    if (this.loaded || !this.dir) return;
    if (fs.existsSync(this.dir)) {
      safeDirectory(this.dir);
      for (const file of fs.readdirSync(this.dir, {withFileTypes:true})) {
        if (!file.isFile() || !file.name.endsWith('.json') || !ID.test(file.name.slice(0, -5))) continue;
        const name = path.join(this.dir, file.name);
        try {
          if (fs.statSync(name).size > 32768) continue;
          const row = JSON.parse(fs.readFileSync(name, 'utf8'));
          if (file.name !== row.id + '.json' || !ID.test(row.attemptId)
              || !Number.isSafeInteger(row.expiresAt) || row.expiresAt > this.now() + DAY
              || typeof row.accountHash !== 'string' || typeof row.target !== 'string'
              || typeof row.file !== 'string' || typeof row.emotion !== 'string'
              || !['plugin_file', 'plugin_url', 'plugin', 'chat', 'manual'].includes(row.source)) continue;
          // 进程可能在按下发送键之后、写回执之前退出。只恢复结果，永不重新排队。
          if (['queued', 'sending'].includes(row.status)) {
            row.status = 'unconfirmed';
            row.delivery = null;
          }
          this.records.set(row.id, row);
        } catch (err) { this._warn(err, '读取补发记录失败'); }
      }
    }
    this.loaded = true;
    this.prune();
  }

  prune() {
    const now = this.now();
    for (const [id, row] of this.records) {
      if (row.expiresAt > now) continue;
      this.records.delete(id);
      try {
        safeDirectory(this.dir);
        fs.unlinkSync(path.join(this.dir, id + '.json'));
      } catch (err) {
        if (err.code !== 'ENOENT') this._warn(err, '清理已过期补发记录失败');
      }
    }
    if (!this.records.size) this.stop();
    else if (!this.timer) {
      this.timer = setInterval(() => this.prune(), 60_000);
      this.timer.unref();
    }
  }

  stop() {
    clearInterval(this.timer);
    this.timer = null;
  }

  rows(account) {
    if (!account) return [];
    this.load();
    this.prune();
    const owner = hash(account);
    return [...this.records.values()].filter(row => row.accountHash === owner);
  }

  _save(row) {
    if (!this.dir || !ID.test(row.id)) throw new Error('补发记录存储不可用');
    safeDirectory(this.dir);
    replaceFileAtomicSync(path.join(this.dir, row.id + '.json'), JSON.stringify(row));
    this.records.set(row.id, row);
    if (!this.timer) this.prune();
  }

  // 在交给桥接前持久化本次尝试。即使建单后立刻断电，原记录也不会重新变成可补发。
  reserve(row, attemptId) {
    if (this.records.get(row.id) !== row || row.expiresAt <= this.now()) throw new Error('补发记录已变化');
    this._save({ ...row, attemptId, status:'queued', updatedAt:this.now(), delivery:null });
  }

  finish(job, directory) {
    if (!job.account || !this.dir || (!job.retryOf && !['failed', 'unconfirmed'].includes(job.status))) return;
    try {
      this.load();
      const now = job.finishedAt || this.now();
      const row = job.retryOf ? this.records.get(job.retryOf) : original(job, directory, now);
      if (!row || row.expiresAt <= this.now() || (job.retryOf && row.attemptId !== job.id)) return;
      const status = job.status === 'cancelled' && job.claimed ? 'unconfirmed' : job.status;
      this._save({ ...row, attemptId:job.id, status, updatedAt:now, delivery:receipt(job) });
    } catch (err) {
      // 旧文件若停在已占用状态，重启后仍按未确认处理，不凭内存里的错误文本重试。
      job.historyUnavailable = true;
      this._warn(err, '写入补发记录失败');
    }
  }
}

module.exports = { StickerDeliveryHistory, hash, DAY };
