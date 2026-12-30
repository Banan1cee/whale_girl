'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { tagId } = require('../infra/privacy');
const { refreshFor } = require('./contacts');
const stickers = require('../adapters/stickers');
const meanings = require('../adapters/stickerMeanings');
const { sendDenial } = require('../core/wechatSendPolicy');
const { hash, DAY } = require('./stickerDeliveryHistory');

const BEFORE_ATTACHMENT = {
  resolve: ['ambiguous_title', 'no_searchable_alias', 'target_unresolved'],
  open: ['open_failed', 'window_unavailable'],
  title: ['title_mismatch'],
  prepare: ['precheck_failed', 'activity_blocked', 'account_unverified', 'clipboard_unavailable'],
};
const verifiedFailure = d => d?.attachmentStarted === false && d.submitAttempted === false
  && d.draftMayRemain === false && BEFORE_ATTACHMENT[d.phase]?.includes(d.reason) === true;
const reject = (message, statusCode = 409) => { throw Object.assign(new Error(message), { statusCode }); };
const normalize = value => String(value || '').trim().replace(/(?:(?:长按|按住)鼠标\s*)?语音输入(?:文字)?$/, '').trim().toLowerCase();

// 缓存只用于决定能否发起补发。桥接仍以微信当前数据库和实际窗口为准。
const indexes = new WeakMap();

function contactIndex(contacts, account) {
  // 同一快照在粘贴前会多次核验。联系人同步整体替换 items，避免每次 gate 都扫描全库。
  if (contacts?.account === account && indexes.has(contacts.items)) return indexes.get(contacts.items);
  const byId = new Map(), titles = new Map();
  if (contacts?.account === account) {
    for (const item of contacts.items) {
      byId.set(item.wxid, item);
      for (const title of [item.remark, item.name, item.wechatId, item.wxid].map(normalize)) {
        if (!title) continue;
        if (titles.has(title) && titles.get(title) !== item.wxid) titles.set(title, null);
        else titles.set(title, item.wxid);
      }
    }
  }
  const lookup = id => {
    if (id === 'filehelper') return { label:'文件传输助手', blocked:'' };
    const item = byId.get(id);
    const label = item?.label || '收件人待核验';
    if (!id) return { label, blocked:'identity_unknown' };
    if (contacts?.account !== account || !contacts.complete || refreshFor(contacts, account)) {
      return { label, blocked:'contacts_incomplete' };
    }
    if (!item) return { label, blocked:'target_missing' };
    const unique = [item.remark, item.name, item.wechatId].find(value =>
      value && !/^(?:wxid_)|@chatroom$/i.test(value) && titles.get(normalize(value)) === id);
    return { label:unique || label, blocked:unique ? '' : 'ambiguous_title' };
  };
  if (contacts?.account === account) indexes.set(contacts.items, lookup);
  return lookup;
}

function permission(service, row, label) {
  if (row.source.startsWith('plugin') !== Boolean(row.plugin)) return 'grant_revoked';
  if (row.plugin && service.pluginAllowed?.(row.plugin, row.plugin.pluginCall) !== true) return 'grant_revoked';
  if (sendDenial(service.config, { chatId:row.target, chatTitle:label,
    isGroup:row.target.endsWith('@chatroom') }, service.contacts)) return 'policy_blocked';
  return '';
}

function packSource(service, row, check = false) {
  try {
    const index = meanings.forConfig(service.config);
    // 重启后用户可能先进入最近发图，此时图库尚未执行异步扫描。
    index.packs.load();
    const image = index.items().find(item => item.id === row.imageId && item.hash === (row.digest || row.imageHash)
      && item.emotion === row.emotion && item.packId && item.metadata.enabled !== false);
    if (!image) return null;
    const archive = index.packs.file(image.packId);
    if (!stickers.regularFile(archive, index.packs.dir) || fs.existsSync(archive + '.disabled')) return null;
    if (check) index.packs.bytes(image, true);
    return image;
  } catch { return null; }
}

// 轮询列表时复用上次校验，避免重复读大图。建单、领取和操作微信时都重新读原件。
const previews = new WeakMap();
function availableInList(service, row, dir) {
  if (row.emotion.startsWith('pack:')) return Boolean(packSource(service, row));
  const file = path.resolve(dir, row.file);
  if (!stickers.regularFile(file, dir)) return false;
  try {
    const stat = fs.statSync(file, { bigint: true });
    const version = [stat.ino, stat.ctimeNs, stat.mtimeNs, stat.size].join('/');
    const cached = previews.get(row);
    if (!cached || cached.version !== version) {
      previews.set(row, { version, digest: meanings.imageHash(file, dir) });
    }
    return previews.get(row).digest === row.digest && meanings.lookup(service.config, file)?.metadata.enabled !== false;
  } catch { return false; }
}

function blockedBy(service, row, target, dir, preview = false) {
  if (row.status !== 'failed') return row.status === 'unconfirmed' ? 'check_wechat' : 'not_failed';
  if (row.delivery?.draftMayRemain) return 'check_wechat';
  if (row.delivery?.reason === 'image_invalid') return 'image_unavailable';
  if (!verifiedFailure(row.delivery)) return 'missing_evidence';
  if (!row.target) return 'identity_unknown';
  if (row.delivery.phase === 'resolve' &&
      !(service.contacts?.refreshCompletedRequest >= row.updatedAt)) return 'refresh_required';
  if (target.blocked) return target.blocked;
  if (row.directoryHash !== hash(dir) || !/^[a-f0-9]{64}$/.test(row.digest)) return 'image_unavailable';
  if (preview && !availableInList(service, row, dir)) return 'image_unavailable';
  if (service._activeTarget(target.label, row.target)) return 'in_flight';
  return permission(service, row, target.label);
}

function recentDeliveries(service) {
  service.requireEnabled();
  const account = service.account();
  if (!account) return { accountReady:false, items:[] };
  const lookup = contactIndex(service.contacts, account);
  const rows = new Map();
  const dir = stickers.stickerDir(service.config, service.config.root);
  for (const row of service.history.rows(account)) {
    const target = lookup(row.target);
    const blocked = blockedBy(service, row, target, dir, true);
    const uncertain = ['missing_evidence','check_wechat'].includes(blocked);
    rows.set(row.id, { id:row.id, attemptId:row.attemptId, label:target.label, source:row.source,
      status:uncertain ? 'unconfirmed' : row.status, phase:row.delivery?.phase || 'unknown',
      reason:row.delivery?.reason || '', updatedAt:row.updatedAt, expiresAt:row.expiresAt,
      canRetry:!blocked, blocked });
  }
  // 成功和排队可从内存补齐；历史记录被轮换出去也不能失去 24 小时内的失败项。
  for (const job of service.jobs.values()) {
    if (job.account !== account) continue;
    const id = job.retryOf || job.id;
    const stored = rows.get(id);
    if (stored && stored.attemptId !== job.id) continue;
    if (stored && job.historyUnavailable) {
      stored.status = 'unconfirmed';
      stored.blocked = 'history_unavailable';
      stored.canRetry = false;
      continue;
    }
    if (stored) {
      if (job.status === 'sending') stored.status = 'sending';
      continue;
    }
    if (job.retryOf || (job.finishedAt || job.at) + DAY <= service.now()) continue;
    rows.set(id, { id, attemptId:job.id, label:lookup(job.chatUsername).label, source:job.pluginId ? 'plugin' : job.key ? 'chat' : 'manual',
      status:job.status, phase:job.delivery?.phase || 'unknown', reason:job.delivery?.reason || '',
      updatedAt:job.finishedAt || job.at, expiresAt:0, canRetry:false,
      blocked:job.historyUnavailable ? 'history_unavailable' : 'not_failed' });
  }
  return { accountReady:true, items:[...rows.values()].sort((a,b) => b.updatedAt - a.updatedAt)
    .map(row => ({ ...row, trace:tagId(row.attemptId) })) };
}

function sameImage(service, row, dir) {
  if (row.emotion.startsWith('pack:')) {
    const index = meanings.forConfig(service.config);
    const image = packSource(service, row);
    if (!image) reject('原图包已停用或图片已变化');
    try { return index.packs.stage(image, dir); }
    catch { reject('原图包已失效，请检查图库'); }
  }
  const file = path.resolve(dir, row.file);
  if (meanings.imageHash(file, dir) !== row.digest || meanings.lookup(service.config, file)?.metadata.enabled === false) {
    reject('原图已删除、已替换或已停用');
  }
  return file;
}

function retryImage(service, id, attemptId) {
  service.requireEnabled();
  const account = service.account();
  if (!account) reject('请先核验原发送账号');
  const row = service.history.rows(account).find(item => item.id === id);
  if (!row) reject('补发记录已过期或当前账号不匹配', 404);
  if (attemptId !== row.attemptId) reject('这条记录已有新的补发尝试，请刷新');
  const target = contactIndex(service.contacts, account)(row.target);
  const dir = stickers.stickerDir(service.config, service.config.root);
  const reason = blockedBy(service, row, target, dir);
  if (reason) reject('当前不能补发，请刷新查看最新状态', reason === 'grant_revoked' ? 403 : 409);
  const file = sameImage(service, row, dir);
  const pack = row.emotion.startsWith('pack:');
  let attempt;
  try {
    if (service.account() !== account || service.now() >= row.expiresAt) reject('账号已变化或补发已过期');
    attempt = service.add({ emotion:row.emotion, path:file, imageHash:row.digest, imageId:row.imageId,
      retryOf:id, retryExpiresAt:row.expiresAt }, target.label, row.target, 'wechat:' + row.target, 'queued', row.plugin);
    const job = service.jobs.get(attempt.id);
    if (pack) Object.defineProperty(job, 'stagedPath', { value:file });
    // 从查验到占用再到返回之间没有异步切换。持久化失败时撤掉尚不可见的内存任务。
    service.history.reserve(row, attempt.id);
  } catch (err) {
    if (attempt) service.jobs.delete(attempt.id);
    if (pack && stickers.regularFile(file, dir)) {
      try { fs.unlinkSync(file); } catch { /* 临时文件可能被占用 */ }
    }
    if (err.statusCode) throw err;
    reject('无法保存补发状态，未发送图片', 503);
  }
  service.logger?.info?.('[sticker] stage=retry result=queued original=' + tagId(id) + ' job=' + tagId(attempt.id));
  return { id:attempt.id, status:'queued' };
}

function retryStillAllowed(service, job) {
  if (!job.retryOf) return true;
  if (job.retryExpiresAt <= service.now() || job.account !== service.account()) return false;
  const target = contactIndex(service.contacts, job.account)(job.chatUsername);
  return !target.blocked && !sendDenial(service.config, { chatId:job.chatUsername,
    chatTitle:target.label, isGroup:job.chatUsername.endsWith('@chatroom') }, service.contacts);
}

module.exports = { recentDeliveries, retryImage, retryStillAllowed, packSource };
