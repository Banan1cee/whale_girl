'use strict';

const { LIMITS } = require('../memory/constants');

// 可分享字段必须显式列出，绝不把整个 config、主人账号或权限配置放入人设包。
const NUMBERS = Object.freeze({
  age: [1, 120], privateMaxChars: [40, LIMITS.maxOutputHard], groupMaxChars: [20, LIMITS.maxOutputHard],
  historyTurns: [4, 400], groupHistoryTurns: [2, 300], maxBubbles: [1, 8],
  emojiChance: [0, 1],
});
const STRINGS = Object.freeze({
  personaName: 40, job: 80, appearance: 400, personality: 500, background: 500,
  customPrompt: 24000, ownerName: 24,
});
const BOOLEANS = Object.freeze(['masterRoast', 'proactive', 'opinions']);

function portableFields(data = {}, { local = false } = {}) {
  const out = {};
  for (const [key, max] of Object.entries(STRINGS)) {
    if (typeof data[key] === 'string') out[key] = key === 'customPrompt' && local
      ? data[key].trim() : data[key].trim().slice(0, max);
  }
  for (const [key, [min, max]] of Object.entries(NUMBERS)) {
    if (typeof data[key] !== 'number' || !Number.isFinite(data[key])) continue;
    const value = key === 'emojiChance' ? data[key] : Math.trunc(data[key]);
    out[key] = Math.max(min, Math.min(max, value));
  }
  for (const key of BOOLEANS) if (typeof data[key] === 'boolean') out[key] = data[key];
  if (['关', '少', '正常', '多'].includes(data.emoji)) out.emoji = data.emoji;
  if (Array.isArray(data.aliases)) out.aliases = data.aliases.filter(v => typeof v === 'string')
    .map(v => v.trim().slice(0, 40)).filter(Boolean).slice(0, 30);
  return out;
}

// 旧预设和表单也可能传数字字符串，不能在重新载入时套用另一套上限。
function replyCharLimit(key, value) {
  const [min, max] = NUMBERS[key];
  const fallback = key === 'privateMaxChars' ? 140 : 70;
  return Math.max(min, Math.min(max, Math.trunc(Number(value) || fallback)));
}

module.exports = { portableFields, replyCharLimit, NUMBERS, STRINGS, BOOLEANS };
