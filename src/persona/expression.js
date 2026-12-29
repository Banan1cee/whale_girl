'use strict';

const { LIMITS } = require('../memory/constants');

// 表达层不读取或改写人设存档；开关随当前配置构造，避免缓存旧值。
const STANDING_ROAST = '主动顶嘴：开启。仅对已认证的主人保持嘴硬的口吻，不辱骂，不改变角色的感情、关系、事实判断或办事态度。';

function conversationPreferences(config) {
  const p = config.persona || {};
  return [
    '【当前交流偏好】用户设置只在对应的表达方式上优先于人设。',
    p.proactive === false
      ? '- 主动延伸话题：关闭。不另起话题，仍可作必要的澄清。'
      : '- 主动延伸话题：开启。可以延伸相关话题。',
    p.opinions === false
      ? '- 主动表达观点：关闭。少主动表态，被问时仍可表达意见，事实错误仍可纠正。'
      : '- 主动表达观点：开启。可以表达自己的观点。',
  ].join('\n');
}

const KAOMOJI = ['(๑•̀ㅂ•́)و✧', '(´･_･`)', '(╯°□°)╯', 'qwq', '(｡•́︿•̀｡)', '( ˘ω˘ )', '(๑>؂<๑)', 'ᕕ( ᐛ )ᕗ', '（＝ω＝）', '(；´д｀)'];
const EMOJI_LEVEL_CHANCE = { 关: 0, 少: 0.12, 正常: 0.3, 多: 0.65 };

function maxCharsFor(config, msg = {}) {
  const chat = config.chat || {};
  const hard = LIMITS.maxOutputHard || 4000;
  const want = msg.chatType === 'group' ? chat.groupMaxChars : chat.privateMaxChars;
  return Math.max(20, Math.min(Number(want) || LIMITS.maxOutputNormal, hard));
}

function emojiChanceFor(config) {
  const level = String((config && config.persona && config.persona.emojiLevel) || '正常').trim();
  if (level === '关') return 0;
  const explicit = Number(config && config.chat && config.chat.emojiChance);
  // 启动器的滑块会把“关”保存成 0。0 是明确的关闭值，不能再被当成
  // “没有设置”而回退到人设档位，否则面板显示 0，实际仍会随机发出表情。
  if (Number.isFinite(explicit) && explicit >= 0) return Math.min(1, explicit);
  return EMOJI_LEVEL_CHANCE[level] === undefined ? EMOJI_LEVEL_CHANCE['正常'] : EMOJI_LEVEL_CHANCE[level];
}

function emojiLines(config) {
  const chance = Math.round(emojiChanceFor(config) * 100);
  return '【颜文字 / emoji】' + (chance === 0
    ? '已关闭，正文不使用。'
    : `由发送层按 ${chance}% 的概率添加，正文不重复添加。`);
}

function kaomojiPick(rng = Math.random) {
  return KAOMOJI[Math.floor(rng() * KAOMOJI.length)] || KAOMOJI[0];
}

module.exports = { STANDING_ROAST, conversationPreferences, maxCharsFor, emojiLines, emojiChanceFor, kaomojiPick, KAOMOJI, EMOJI_LEVEL_CHANCE };
