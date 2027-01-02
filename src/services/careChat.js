'use strict';

const care = require('./care');
const { hasToolMarkup } = require('../llm/client');
const { isVerifiedOwner, sameWxid, looksLikeWxid } = require('../core/master');
const time = require('../infra/time');
const { describeError } = require('../infra/errors');

/**
 * 主动搭话没有本轮发言者，称呼只能依据实际投递对象。
 * 演示模式（没 Key）直接用内置台词，省得等模型；有 Key 就带着最近聊天生成，避免每次同一句。
 */
async function careForChat(runtime, chatId, { groupIdle = false } = {}) {
  const personaCfg = runtime.config.persona || {};
  const contact = runtime.contacts?.get?.(chatId);
  const isGroup = groupIdle || /@chatroom$/i.test(chatId) || contact?.isGroup === true;
  const isMaster = !isGroup && isVerifiedOwner(runtime.config, { platform: 'wechat', senderId: chatId });
  // 联系人缺少昵称时会拿内部编号占位，不能把它当作对话里的称呼。
  const nickname = String(contact?.name || '').trim();
  const name = sameWxid(nickname, chatId) || sameWxid(nickname, contact?.wxid) || looksLikeWxid(nickname) ? '' : nickname;
  const fallback = () => isGroup ? '大家今天有没有碰到什么有意思的事？' : care.pickTemplate();
  const hour = time.hourOfDay(Date.now(), time.resolveTimeZone(runtime.config));
  let recent = [];
  let recentCare = [];
  if (chatId) {
    // 群主动搭话和冷场开场都只读群历史，禁止串入同名私聊。
    for (const key of (isGroup ? [`wechat:g:${chatId}`] : [`wechat:u:${chatId}`, chatId])) {
      try {
        const msgs = runtime.store.messages(key, 12) || [];
        if (msgs.length) {
          recent = msgs
            .filter((m) => m && m.text)
            .map((m) => `${m.role === 'user' ? (isGroup ? (m.name || '群友') : '对方') : (personaCfg.name || '我')}：${String(m.text).slice(0, 60)}`);
          recentCare = runtime.store.recentCareMessages(key, 5)
            .map((m) => `${personaCfg.name || '我'}：${String(m.text).slice(0, 60)}`);
          break;
        }
      } catch {
        recent = [];
      }
    }
  }
  if (runtime.llm.isMock) {
    return { ok: true, text: fallback(), mock: true, hour };
  }
  try {
    const { system, user } = care.buildCarePrompt({
      persona: personaCfg, chat: runtime.config.chat, recent, recentCare, name, hour, isMaster, isGroup, groupIdle,
    });
    const raw = await runtime.llm.complete({ system, purpose: 'chat', turns: [{ role: 'user', content: user }] });
    if (hasToolMarkup(raw)) return { ok: true, text: fallback(), mock: true, fallback: true, hour };
    let text = care.cleanCareText(raw) || fallback();
    if (isGroup) {
      const addresses = new Set(['主人', String(personaCfg.ownerName || '').trim()]);
      for (const who of addresses) {
        if (who && text.startsWith(who) && /^(?:$|[\s，,：:！!~～…?？。])/.test(text.slice(who.length))) {
          text = fallback();
          break;
        }
      }
    }
    return { ok: true, text, mock: false, hour };
  } catch (err) {
    runtime.logger.warn('搭话模型失败，用内置台词：' + describeError(err));
    return { ok: true, text: fallback(), mock: true, fallback: true, hour };
  }
}

module.exports = { careForChat };
