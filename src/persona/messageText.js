'use strict';

const { limitText } = require('../core/textLimit');

function aliasList(config, extraNames = []) {
  const aliases = (config.persona && config.persona.aliases) || [];
  const name = config.persona && config.persona.name;
  const extra = Array.isArray(extraNames) ? extraNames : [];
  return [...new Set([name, ...aliases, ...extra].map((x) => String(x || '').trim()).filter(Boolean))]
    .sort((a, b) => b.length - a.length);
}

function cleanIncomingForPersona(text, config, extraNames = [], { group = false } = {}) {
  let s = String(text || '').replace(/\u2005/g, ' ').replace(/\u200b/g, '');
  const aliases = aliasList(config, extraNames);
  let hadAlias = false;
  // 系统生成的图片说明可能含角色名，但不代表用户真的点名。
  if (/^（对方/.test(s)) return { text: s.trim(), atMe: false, hadAlias: false };
  // 群里「点名唤醒」和「传给模型的原话」分开。只剥一次明确的开头称呼。
  let groupText = s;
  let prefixFound = false;
  for (const alias of aliases) {
    const escaped = alias.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    const atBoundary = '(?=$|[\\s，,：:！!~～…?？。\\-—])';
    if (group && !prefixFound) {
      const prefix = new RegExp(`^\\s*(?:[@＠]\\s*${escaped}(?![娘鱼鲸乐妹姐哥儿仔])|${escaped}${atBoundary})[\\s，,：:！!~～\\-—]*`);
      if (prefix.test(groupText)) {
        hadAlias = true;
        prefixFound = true;
        groupText = groupText.replace(prefix, '');
      }
    }
    const atRe = new RegExp(`@\\s*${escaped}${atBoundary}`, 'g');
    if (atRe.test(s)) { hadAlias = true; s = s.replace(atRe, ' '); }
    const bareBoundary = '(?=$|[\\s，,：:！!~～…?？。\\-—]|[你我他她它今明昨在有是想要能会可帮给跟来去看听说问怎为干做吃喝睡别快先再这那真太好还就又请把让])';
    const bareRe = new RegExp(`^\\s*${escaped}${bareBoundary}\\s*[，,：:！!~～\\-—]*\\s*`, 'g');
    if (bareRe.test(s)) { hadAlias = true; s = s.replace(bareRe, ''); }
    if (alias.length >= 2) {
      const midRe = new RegExp(`${escaped}(?![娘鱼鲸乐妹姐哥儿仔])\\s*[，,：:！!~～\\-—]*`, 'g');
      if (midRe.test(s)) { hadAlias = true; s = s.replace(midRe, ' ').replace(/[ \t]{2,}/g, ' ').trim(); }
    }
  }
  s = (group ? groupText : s).replace(/[ \t]{2,}/g, ' ').trim();
  return { text: s, atMe: hadAlias, hadAlias };
}

function splitBubbles(text, { maxChars = 120, maxBubbles = 2, preferSeparate = false } = {}) {
  const limit = Math.max(8, Number(maxChars) || 120);
  const raw = limitText(String(text || '').replace(/\r\n?/g, '\n').trim(), limit);
  if (!raw) return [];
  const maxN = Math.max(1, Math.floor(Number(maxBubbles) || 1));
  if (maxN === 1) return [raw];
  let separator = /\n+/g;
  if (!raw.includes('\n')) {
    if (!preferSeparate) return [raw];
    separator = /(?<=[。！？!?；;])(?=\s*[^。！？!?；;\s])/g;
    if (!raw.match(separator)) separator = /(?<=，)(?=\s*\S)/g;
  }
  // 气泡数耗尽后，剩余正文连同空行一起留在最后一条，避免按 UTF-16 长度二次裁剪。
  const out = [];
  let start = 0;
  for (const match of raw.matchAll(separator)) {
    const part = raw.slice(start, match.index).trim();
    if (part) out.push(part);
    start = match.index + match[0].length;
    if (out.length === maxN - 1) break;
  }
  const rest = raw.slice(start).trim();
  if (rest) out.push(rest);
  return out;
}

module.exports = { aliasList, cleanIncomingForPersona, splitBubbles };
