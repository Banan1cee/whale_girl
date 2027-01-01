'use strict';

/**
 * 群内社交称呼：同一群友反复喊鲸鲸某个称呼，或反复要求鲸鲸用某个称呼叫他。
 * 只做可复现的规则统计，不调用模型，也不从第三人称转述里猜人。
 */
const { isSensitiveText, knownSubject, SOCIAL_TITLES, REPEAT_THRESHOLD, socialText } = require('./share');
const { usableMessage } = require('./text');

const TITLE_PATTERN = SOCIAL_TITLES.slice().sort((a, b) => b.length - a.length).join('|');
// 只认完整请求或开头的直接招呼。句中出现称呼可能是在否定、复述或谈论别人。
const ASK_RE = new RegExp(`^(?:以后|之后|平时)?(?:你就|你要|你可以|你|请)?(?:叫我|喊我|称呼我|管我叫)(?:一声|一下|做)?[「“"'‘]?(${TITLE_PATTERN})[」”"'’]?(?:吧|呀|就好|就行)?[。！!]*$`);
const TITLE_RE = new RegExp(`^(${TITLE_PATTERN})(?:[，,、]|你好|在吗|早安|晚安|带带我|帮我|请问|辛苦了|[！!？?。]*$)`);

function cleanName(value) {
  const name = String(value == null ? '' : value).replace(/[\x00-\x1f\x7f]/g, ' ').replace(/\s+/g, ' ').trim();
  return !name || isSensitiveText(name) ? '群友' : name.slice(0, 20);
}

/**
 * 判断一条群消息里的称呼语义。
 * 「叫我大佬」必须是否定/转述之外的直接请求；只有 addressedToBot 的消息才把称呼算到鲸鲸头上，
 * 否则旁听里「大佬」可能是在喊别人。
 */
function detectSocial(text, { addressedToBot = false } = {}) {
  const body = String(text == null ? '' : text).replace(/\s+/g, '');
  if (!body || body.length > 120) return null;
  const asked = ASK_RE.exec(body);
  if (asked) return { kind: 'ask_call', title: asked[1] };
  if (!addressedToBot || /(?:叫|喊|称呼)(?:我|他|她|它|别人|人家)/.test(body)) return null;
  const called = TITLE_RE.exec(body);
  return called ? { kind: 'call_bot', title: called[1] } : null;
}

function findRepeated(messages, uid, { threshold = REPEAT_THRESHOLD } = {}) {
  if (!knownSubject(uid) || !Array.isArray(messages)) return [];
  const last = messages.at(-1);
  if (!usableMessage(last) || last.uid !== uid || last.role !== 'user') return [];
  const current = detectSocial(last.text, { addressedToBot: last.addressedToBot === true });
  if (!current) return [];
  // msgId 标识同一次投递，id 标识本地证据行。重放时本地 id 可能已经变了。
  const deliveries = new Set();
  const evidence = new Set();
  for (const row of messages.slice(-80)) {
    if (!usableMessage(row) || !row.id || row.uid !== uid || row.role !== 'user' || row.chatId !== last.chatId) continue;
    // 记忆层拿不到引用对象与机器人的可靠绑定。宁可少学一次，也不能把对群友说的话记给鲸鲸。
    if (row.replyToUserId || row.replyToName || row.mentionedNames?.length || row.inferredTargetNames?.length) continue;
    if (row.msgId && deliveries.has(row.msgId)) continue;
    if (row.msgId) deliveries.add(row.msgId);
    const hit = detectSocial(row.text, { addressedToBot: row.addressedToBot === true });
    if (hit?.kind === current.kind && hit.title === current.title) evidence.add(row.id);
  }
  if (!evidence.has(last.id) || evidence.size < Math.max(REPEAT_THRESHOLD, threshold)) return [];
  return [{ ...current, count: evidence.size, evidence: [...evidence] }];
}

function socialFact(entry, hit) {
  const name = cleanName(entry && entry.name);
  const title = hit?.title;
  const text = socialText(name, hit?.kind, title);
  if (!text) return null;
  return {
    text: text.slice(0, 80),
    key: `social:${hit.kind}:${title}`,
    kind: 'social',
    confidence: 0.75,
    evidence: hit.evidence,
  };
}

module.exports = {
  SOCIAL_TITLES,
  REPEAT_THRESHOLD,
  detectSocial,
  findRepeated,
  socialFact,
  cleanName,
};
