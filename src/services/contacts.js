'use strict';

/**
 * 联系人缓存。
 *
 * 微信的 wxid 只能从微信自己的库里读，Node 这边读不到；桥接（Python）有权限，
 * 所以由桥接定期把「联系人 + 群」的精简清单推上来，这里落一份缓存，
 * 给启动器的选择器（白名单 / 黑名单）和 care 的目标解析用。
 *
 * 只是一份缓存：读不到就是空的，不报错、不影响聊天。
 */

const fs = require('node:fs');
const path = require('node:path');
const { clean } = require('../infra/text');
const { describeError } = require('../infra/errors');

const MAX_ITEMS = 5000;

// 只有在线桥接已核验的发送账号能限定本次读取；离线选择器仍可查看本地缓存。
function verifiedWechatAccount(runtime) {
  const gw = runtime.gateways?.get?.('wechat');
  return gw?.bridge?.accountOk === true && gw.bridgeStatus?.().online ? gw.bridge.accountWxid || '' : '';
}

function refreshFor(cache, account) {
  return cache?.refreshAccount && account && cache.refreshAccount !== account ? 0 : cache?.refreshRequestedAt || 0;
}

function emptySummary() {
  return { updatedAt: 0, total: 0, complete: false, source: 'unknown',
    counts: { users: 0, groups: 0, services: 0, unknown: 0, excluded: 0 } };
}
const excluded = (item) => item && !item.isGroup && item.wxid !== 'filehelper'
  && !String(item.wxid || item.username || '').endsWith('@chatroom')
  && ['deleted', 'non_friend'].includes(item.relationship);

/** 一条联系人记录只保留这几样，别把头像、备注原文之外的东西全塞进来 */
function normalizeItem(item) {
  if (!item || typeof item !== 'object') return null;
  const wxid = clean(item.wxid || item.username, 120);
  if (!wxid || excluded(item)) return null;
  const isGroup = item.isGroup === true || /@chatroom$/i.test(wxid);
  const name = clean(item.name || item.nick_name || item.nickName || wxid, 80);
  const remark = clean(item.remark, 80);
  const wechatId = isGroup ? '' : clean(item.wechatId, 120);
  return {
    wxid,
    name: name || wxid,
    remark,
    isGroup,
    relationship: isGroup ? 'group' : wxid === 'filehelper' ? 'service'
      : item.relationship === 'friend' ? 'friend' : 'unknown',
    ...(wechatId ? { wechatId } : {}),
    // 显示用：有备注先显示备注
    label: remark || name || wxid,
  };
}

class ContactsCache {
  constructor(config, { logger = null } = {}) {
    this.config = config;
    this.logger = logger;
    this.file = config && config.paths && config.paths.dataDir
      ? path.join(config.paths.dataDir, 'contacts-cache.json')
      : '';
    this.account = '';
    this.updatedAt = 0;
    this.complete = false;
    this.source = 'unknown';
    this.excluded = 0;
    this.refreshRequestedAt = 0;
    this.refreshAccount = '';
    this.refreshCompletedRequest = 0;
    this.items = [];
    this.load();
  }

  load() {
    try {
      const raw = JSON.parse(fs.readFileSync(this.file, 'utf8').replace(/^\uFEFF/, '')) || {};
      this.account = clean(raw.account, 120);
      this.updatedAt = Number(raw.updatedAt) || 0;
      this.complete = raw.complete === true;
      this.source = raw.source || 'unknown';
      this.excluded = Number(raw.excluded) || 0;
      this.refreshCompletedRequest = Number(raw.refreshCompletedRequest) || 0;
      this.items = Array.isArray(raw.items) ? raw.items.map(normalizeItem).filter(Boolean) : [];
    } catch {
      this.items = [];
    }
    return this;
  }

  save() {
    if (!this.file) return false;
    try {
      fs.mkdirSync(path.dirname(this.file), { recursive: true });
      const body = JSON.stringify({ account: this.account, updatedAt: this.updatedAt, items: this.items,
        complete: this.complete, source: this.source, excluded: this.excluded,
        refreshCompletedRequest: this.refreshCompletedRequest });
      // 原子写：写临时文件再改名，免得半截文件把缓存读坏
      const tmp = this.file + '.tmp';
      fs.writeFileSync(tmp, body, 'utf8');
      fs.renameSync(tmp, this.file);
      return true;
    } catch (err) {
      if (this.logger) this.logger.warn('联系人缓存写入失败：' + describeError(err));
      return false;
    }
  }

  /** 完整快照覆盖；同账号的降级快照只补充、更新可用字段。 */
  sync({ account = '', items = [], at = 0, complete = true, source = 'unknown',
    excluded: skipped = 0, refreshRequest = 0 } = {}) {
    const nextAccount = clean(account, 120);
    const timestamp = Number(at) || Date.now();
    const sameAccount = nextAccount === this.account;
    if (sameAccount && timestamp < this.updatedAt) {
      return { count: this.items.length, updatedAt: this.updatedAt, account: this.account, stale: true };
    }
    const rows = Array.isArray(items) ? items : [];
    const invalid = new Set(rows.filter(excluded).map(item => clean(item.wxid || item.username, 120)));
    const list = rows.map(normalizeItem).filter(Boolean);
    const full = complete === true && source !== 'search_fallback' && Array.isArray(items)
      && rows.length <= MAX_ITEMS && list.length + invalid.size === rows.length;
    const partial = !full && sameAccount;
    // 降级查询最多只有一页。先保留原顺序再更新，防止在 5000 条边界把未读到的人挤掉。
    const merged = partial ? new Map(this.items.map(item => [item.wxid, item])) : new Map();
    for (const id of invalid) merged.delete(id);
    const seen = new Set(invalid);
    for (const item of list) {
      if (seen.has(item.wxid)) continue;
      seen.add(item.wxid);
      const prior = merged.get(item.wxid);
      if (!prior && merged.size >= MAX_ITEMS) continue;
      merged.set(item.wxid, prior ? normalizeItem({
        ...prior, ...item,
        name: item.name === item.wxid ? prior.name : item.name,
        remark: item.remark || prior.remark,
        wechatId: item.wechatId || prior.wechatId,
        relationship: item.relationship === 'unknown' ? prior.relationship : item.relationship,
      }) : item);
    }
    const deduped = [...merged.values()];
    this.account = nextAccount;
    this.updatedAt = timestamp;
    this.complete = full;
    this.source = ['database', 'search_fallback'].includes(source) ? source : 'unknown';
    this.excluded = invalid.size + (Number.isSafeInteger(skipped) && skipped > 0 ? skipped : 0);
    if (!sameAccount) this.refreshCompletedRequest = 0;
    if (full && nextAccount && this.refreshRequestedAt && refreshRequest === this.refreshRequestedAt
        && (!this.refreshAccount || this.refreshAccount === nextAccount)) {
      this.refreshCompletedRequest = refreshRequest;
      this.refreshRequestedAt = 0;
      this.refreshAccount = '';
    }
    this.items = deduped;
    this.save();
    return { count: deduped.length, updatedAt: this.updatedAt, account: this.account,
      complete: this.complete, source: this.source, excluded: this.excluded };
  }

  get(wxid) {
    const id = clean(wxid, 120);
    if (!id || !id.length) return null;
    const exact = this.items.find((item) => item.wxid === id);
    if (exact) return exact;
    // 三号合一：主人/白名单/旧配置里可能填的是自定义微信号（wechatId）或昵称/备注，
    // 不是内部 wxid。稳定标识精确/忽略大小写命中；昵称、备注只有唯一联系人时才认，
    // 重名时返回 null，调用方不能随便挑一个发。
    const folded = id.toLowerCase();
    const stable = this.items.filter((item) => item.wxid.toLowerCase() === folded);
    if (stable.length) return stable.length === 1 ? stable[0] : null;
    // 启动器里看到的是账号目录名（wxid_xxx_c248），联系人缓存里存的是真 wxid（wxid_xxx）。
    // 不归一化的话，白名单/主人里填目录名就永远查不到名字，日志只能显示一串 wxid。
    const want = id.replace(/_[0-9a-f]{4}$/i, '');
    if (want !== id) {
      const stripped = this.items.find((item) => item.wxid === want);
      if (stripped) return stripped;
    }
    if (/^(?:wxid_|filehelper$|unknown$)|@chatroom$/i.test(id)) return null;
    const aliases = this.items.filter((item) => item.wechatId && item.wechatId.toLowerCase() === folded);
    if (aliases.length) return aliases.length === 1 ? aliases[0] : null;
    const named = this.items.filter((item) => [item.name, item.remark, item.label]
      .some((name) => name && String(name).trim().toLowerCase() === folded));
    return named.length === 1 ? named[0] : null;
  }

  /** 按 wxid / 名字 / 备注匹配（大小写不敏感）；空 q 返回全部 */
  search(q = '', { type = 'all' } = {}) {
    const key = clean(q, 40).toLowerCase();
    let list = this.items;
    if (type === 'user') list = list.filter((item) => !item.isGroup);
    else if (type === 'group') list = list.filter((item) => item.isGroup);
    if (key) {
      list = list.filter((item) => item.wxid.toLowerCase().includes(key)
        || item.wechatId?.toLowerCase().includes(key)
        || item.name.toLowerCase().includes(key)
        || item.remark.toLowerCase().includes(key));
    }
    return list;
  }

  summary() {
    const counts = { users: 0, groups: 0, services: 0, unknown: 0, excluded: this.excluded };
    for (const item of this.items) {
      if (item.isGroup) counts.groups++;
      else if (item.relationship === 'service') counts.services++;
      else {
        counts.users++;
        if (item.relationship === 'unknown') counts.unknown++;
      }
    }
    return { updatedAt: this.updatedAt, total: this.items.length, complete: this.complete,
      source: this.source, counts };
  }

  /** 给选择器用的返回体 */
  payload({ q = '', type = 'all' } = {}) {
    const items = this.search(q, { type });
    return { ok: true, account: this.account, ...this.summary(), matched: items.length, items };
  }
}

module.exports = { ContactsCache, normalizeItem, MAX_ITEMS, verifiedWechatAccount, refreshFor, emptySummary };
