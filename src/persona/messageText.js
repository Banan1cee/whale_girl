'use strict';

function aliasList(config, extraNames = []) {
  const aliases = (config.persona && config.persona.aliases) || [];
  const name = config.persona && config.persona.name;
  const extra = Array.isArray(extraNames) ? extraNames : [];
  return [...new Set([name, ...aliases, ...extra].map((x) => String(x || '').trim()).filter(Boolean))]
    .sort((a, b) => b.length - a.length);
}

function cleanIncomingForPersona(text, config, extraNames = [], { group = false } = {}) {
  const raw = String(text || '').replace(/\u2005/g, ' ').replace(/\u200b/g, '').trim();
  // 系统生成的图片说明可能含角色名，但不代表用户真的点名。
  if (/^（对方/.test(raw)) return { text: raw, atMe: false, hadAlias: false };
  let hadAlias = false;
  for (const alias of aliasList(config, extraNames)) {
    const name = alias.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    // 只移除一次明确的开头称呼。正文中的名称可能是翻译、讨论或代码的一部分。
    const prefix = new RegExp('^(?:[@＠]\\s*' + name + '(?![娘鱼鲸乐妹姐哥儿仔])|' +
      name + '(?=$|[\\s，,：:！!~～…?？。\\-—]))[\\s，,：:]*');
    if (prefix.test(raw)) return { text: raw.replace(prefix, '').trim(), atMe: true, hadAlias: true };
    // 群聊里名字也可以出现在句中唤醒，唤醒时仍把整句交给模型。
    if (group && alias.length >= 2 && new RegExp('(?<![“‘「『"\\x27《])' + name + '(?![娘鱼鲸乐妹姐哥儿仔])').test(raw)) {
      hadAlias = true;
    }
  }
  return { text: raw, atMe: hadAlias, hadAlias };
}

const graphemes = new Intl.Segmenter('zh', { granularity: 'grapheme' });

function limitReply(text, maxChars) {
  if (text.length <= maxChars || Array.from(text).length <= maxChars) return text;
  // 配置按码点计数，但截断位置要避开组合表情和附加符号。
  let remaining = maxChars - 1;
  let end = 0;
  for (const { segment } of graphemes.segment(text)) {
    remaining -= Array.from(segment).length;
    if (remaining < 0) break;
    end += segment.length;
  }
  return text.slice(0, end).trimEnd() + '…';
}

function splitBubbles(text, { maxBubbles = 2, preferSeparate = false } = {}) {
  const raw = String(text || '').trim();
  if (!raw) return [];
  const max = Math.max(1, Math.floor(Number(maxBubbles) || 1));
  if (max === 1) return [raw];
  // 保留缩进、标点和链接。只有明确要求分开发送时，才按句子拆单行回复。
  let separators = /\r?\n(?:\r?\n)*/g;
  if (raw.includes('\n')) {
    if (/\n[ \t]/.test(raw)) separators = /(?:\r?\n){2,}/g;
  } else if (preferSeparate) {
    separators = /(?<=[。！？；])(?=[^。！？；])|(?<=[!?;])(?=\s)/g;
    if (!raw.match(separators)) separators = /(?<=，)(?=\S)/g;
  } else return [raw];

  // 超过上限后，剩余正文和原有分隔符一起保留在最后一条。
  const out = [];
  let start = 0;
  for (const match of raw.matchAll(separators)) {
    const part = raw.slice(start, match.index).trim();
    if (part) out.push(part);
    start = match.index + match[0].length;
    if (out.length === max - 1) break;
  }
  const rest = raw.slice(start).trim();
  if (rest) out.push(rest);
  return out;
}

module.exports = { aliasList, cleanIncomingForPersona, limitReply, splitBubbles };
