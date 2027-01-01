'use strict';

/**
 * 跨会话记忆共享的读取策略。
 *
 * 为什么不再恢复旧版 audience / 共享池：v2 已明确移除跨会话副本，
 * 所有记录只属于产生它的 chat。这里只在读取时按「当前会话和白名单来源会话」过滤，
 * 不复制、不改写记录；关闭总开关或移除白名单后，下一次读取立即回到隔离状态。
 */
const { parseBoolean } = require('../infra/configValues');
const { scrubSensitive } = require('../infra/privacy');
const retrieval = require('./retrieval');

/** 可共享类别：称呼/社交、非隐私事实与偏好、事件。隐私标签不在此列。 */
const SHARE_KINDS = Object.freeze(['social', 'fact', 'event']);
const DEFAULT_SHARE_KINDS = Object.freeze(['social']);
const MAX_SHARED_LINES = 6;
// 写入和跨会话读取使用同一组称呼、方向和证据门槛，旧记录不能只靠标签放行。
const SOCIAL_TITLES = Object.freeze(['大小姐', '大佬', '老板', '大哥', '大姐', '哥哥', '姐姐', '老师', '师傅', '帅哥', '美女', '公主', '女王', '殿下', '少爷']);
const REPEAT_THRESHOLD = 3;

function socialText(name, kind, title) {
  if (!SOCIAL_TITLES.includes(title)) return '';
  if (kind === 'ask_call') return `${name} 要鲸鲸喊「${title}」`;
  if (kind === 'call_bot') return `${name} 常喊鲸鲸「${title}」`;
  return '';
}

// 这些内容即使落在可共享类别里也不跨会话：误拒只是少提一句，误放会泄漏隐私。
const SENSITIVE_RE = /(手机号?|电话|微信|身份证|护照|银行卡|密码|住址|家庭地址|门牌|小区|楼栋|单元|住在|(?:路|街|道)\s*\d+|\d+\s*号|工资|年薪|存款|欠款|贷款|信用卡|病情|确诊|住院|抑郁|焦虑症|怀孕|分手|离婚|彩礼|生日|过敏|出生)/;
const DIGITS_RE = /(1[3-9]\d{9}|\d{17}[\dXx]|\b\d{16,19}\b)/;
const CONTACT_RE = /@|邮箱|邮件地址|联系方式|座机|地址|收货人|居住|定位|验证码|密钥|口令|https?:\/\/|wxid_/i;
const HEALTH_RE = /就医|诊断|病历|生病|患病|患有|检查报告|体检|处方|用药|服药|手术|治疗|血压|血糖|糖尿病|癌症|心理咨询/;
const CONFIDENTIAL_RE = /保密|秘密|隐私|私密|仅自己可见|只告诉你|已隐藏|(?:别|不要|不能|不许|不得|禁止|勿|不准)(?:再|对外|跟别人|和别人|给别人)?(?:告诉|说|透露|外传|分享|转发|共享|转述|公开)/;
const MONEY_RE = /[¥￥$€£]|金额|账户|余额|收入|月薪|欠债|转账|汇款|报销|负债|[0-9零一二三四五六七八九十百千万亿两](?:元|块钱|人民币|美元)/;

function isSensitiveText(value) {
  // 先查未裁剪的正文和昵称，防止全角、零宽字符或分段数字绕开已有的隐私规则。
  const text = String(value == null ? '' : value).normalize('NFKC');
  const compact = text.replace(/[\s\p{Cf}]/gu, '');
  return SENSITIVE_RE.test(compact) || CONTACT_RE.test(compact) || HEALTH_RE.test(compact) || CONFIDENTIAL_RE.test(compact)
    || MONEY_RE.test(compact) || DIGITS_RE.test(text) || /\d{7}/.test(compact.replace(/[-().]/g, ''))
    || scrubSensitive(text) !== text;
}

function normalizeSharePolicy(input = {}) {
  const raw = input && typeof input === 'object' ? input : {};
  const chats = new Set((Array.isArray(raw.shareChats) ? raw.shareChats : [])
    .filter((item) => typeof item === 'string' && item && item.length <= 240 && !/\s/.test(item))
    .slice(0, 100));
  const requestedKinds = raw.shareKinds === undefined ? DEFAULT_SHARE_KINDS : raw.shareKinds;
  const kinds = new Set(Array.isArray(requestedKinds)
    ? requestedKinds.filter((item) => SHARE_KINDS.includes(item)) : []);
  return {
    enabled: parseBoolean(raw.crossChatShare) === true,
    chats,
    kinds,
  };
}

/**
 * 把记录归类到 shareKinds；隐私类和旧版未分类记录返回空串，永远不共享。
 * social 写在 preference 记录的 meta.tag 里，不扩 record.KINDS，避免旧档案投影和容量规则跟着改。
 */
function categoryOf(record) {
  if (!record || record.state !== 'active' || record.open || !record.text) return '';
  const meta = record.meta;
  if (!meta || meta.private || meta.sensitive || (meta.subject && meta.subject !== 'self')) return '';
  if (record.kind === 'event') {
    // 事件由整段会话归纳。群里多人的摘要无法按单个主体授权，不能借其中一个人的名义转述。
    if (meta.tag !== undefined && meta.tag !== 'event') return '';
    if (!Array.isArray(meta.participants) || meta.participants.length !== 1
        || meta.participants[0] !== record.subject) return '';
    if ([meta.title, meta.summary, meta.keywords].some(isSensitiveText)) return '';
    return 'event';
  }
  if (record.kind !== 'preference' && record.kind !== 'fact') return '';
  // 没有显式分类依据就不共享：旧记录缺失/空/空白 tag 不能替它猜成 fact。
  const tag = meta.tag;
  if (tag === 'social') {
    const ids = record.source?.messageIds;
    if (!Array.isArray(ids) || new Set(ids.filter(Boolean)).size < REPEAT_THRESHOLD) return '';
    return 'social';
  }
  // 只放行明确的普通事实/偏好；未知标签和隐私标签宁可当作不可共享。
  if (tag === 'fact' || tag === 'preference') return 'fact';
  return '';
}

function knownSubject(uid) {
  return typeof uid === 'string' && uid.trim() !== '' && !/^(?:unknown|anonymous)$/i.test(uid.trim());
}

function shareable(record, policy) {
  if (!record || !knownSubject(record.subject) || !policy || !policy.enabled) return '';
  const category = categoryOf(record);
  if (!category || !policy.kinds.has(category)) return '';
  if (isSensitiveText(record.text)) return '';
  return category;
}

// 短偏好、事件摘要可能截掉原文中的保密要求。只索引本轮确有候选的来源会话，
// 不把原文带到接收方，也不跨轮缓存授权。编号重复时无法判断引用哪一条。
function sourceIndex(chat) {
  const rows = new Map();
  for (const row of chat.messages) {
    if (row.id) rows.set(row.id, rows.has(row.id) ? null : row);
  }
  return rows;
}

function validOrigin(record, category, rows) {
  const ids = record.source.messageIds;
  // 手动写入的独立笔记可能没有关联消息；已有引用时不得用此例外绕过核对。
  if (!Array.isArray(ids)) return false;
  if (!ids.length) return category === 'fact' && record.meta.explicit === true && !record.meta.key;
  return ids.every((id) => {
    const row = rows.get(id);
    return row && row.chatId === record.source.chatId && row.role === 'user'
      && row.uid === record.subject && row.text && !row.error && !row.redacted && !isSensitiveText(row.text);
  });
}

function clip(textValue, max = 140) {
  const text = String(textValue == null ? '' : textValue).replace(/\s+/g, ' ').trim();
  return text.length > max ? text.slice(0, max) : text;
}

/**
 * 从白名单里其他会话取出当前会话可读的记录。
 * 当前会话本身不在白名单时直接返回空：必须双方都在名单里才能互读。
 */
function collectShared({ chatStore, currentKey = '', query = '', now = Date.now(), policy = null, limit = MAX_SHARED_LINES } = {}) {
  const key = String(currentKey || '');
  if (!chatStore || !policy || !policy.enabled || !policy.kinds.size || !policy.chats.has(key)) {
    return { items: [], lines: [] };
  }
  const qTokens = new Set(retrieval.tokens(query));
  const candidates = [];
  const seen = new Set();
  for (const sourceKey of policy.chats) {
    if (sourceKey === key) continue;
    const chat = chatStore.chats && chatStore.chats.get ? chatStore.chats.get(sourceKey) : null;
    if (!chat || chat.deleted || chat.chatId !== sourceKey) continue;
    let records = [];
    try { records = chatStore.recordsOf(chat) || []; } catch { continue; }
    let origins;
    for (const record of records) {
      // subjects 按人存储，同一成员可出现在多个群。目录、记录作用域和原始来源必须相互吻合。
      if (record?.source?.chatId !== sourceKey || record.scope !== `chat:${chat.hash}`) continue;
      const category = shareable(record, policy);
      if (!category) continue;
      origins ??= sourceIndex(chat);
      if (!validOrigin(record, category, origins)) continue;
      const registry = chat.people.get(record.subject);
      if (!registry || registry.uid !== record.subject || registry.chatId !== sourceKey
          || isSensitiveText(registry.name)) continue;
      const name = clip(registry.name || '群友', 20);
      let body;
      if (category === 'social') {
        const parts = String(record.meta.key || '').split(':');
        if (chat.chatType !== 'group' || parts.length !== 3 || parts[0] !== 'social') continue;
        body = socialText(name, parts[1], parts[2]);
        if (record.text !== body) continue;
      } else {
        body = `${name}：${clip(record.text, 120)}`;
      }
      if (!body || isSensitiveText(body)) continue;
      const dedupe = body.replace(/\s+/g, '');
      if (seen.has(dedupe)) continue;
      seen.add(dedupe);
      const haystack = new Set(retrieval.tokens(body));
      let matches = 0;
      for (const token of qTokens) if (haystack.has(token)) matches += 1;
      const ts = Number(record.ts) || 0;
      // 命中当前问句优先；没有明确命中的东西时，只兜底少量最近社交称呼，避免每轮把整份共享档案灌进提示词。
      candidates.push({
        record, category, body, matches, ts,
        line: `[共享] ${body}`,
        score: matches * 10 + Math.max(0, 1 - Math.max(0, Number(now) - ts) / (30 * 86400000)),
      });
    }
  }
  const matched = candidates.filter((item) => item.matches > 0).sort((a, b) => b.score - a.score || b.ts - a.ts);
  const socials = candidates.filter((item) => item.category === 'social').sort((a, b) => b.ts - a.ts).slice(0, 3);
  const picked = [];
  const pickedText = new Set();
  for (const item of [...matched, ...socials]) {
    if (picked.length >= Math.max(1, Number(limit) || MAX_SHARED_LINES)) break;
    const dedupe = item.body.replace(/\s+/g, '');
    if (pickedText.has(dedupe)) continue;
    pickedText.add(dedupe);
    picked.push(item);
  }
  return { items: picked, lines: picked.map((item) => item.line) };
}

module.exports = {
  SOCIAL_TITLES,
  REPEAT_THRESHOLD,
  socialText,
  SHARE_KINDS,
  DEFAULT_SHARE_KINDS,
  MAX_SHARED_LINES,
  SENSITIVE_RE,
  DIGITS_RE,
  isSensitiveText,
  normalizeSharePolicy,
  knownSubject,
  categoryOf,
  shareable,
  collectShared,
};
