'use strict';

const care = require('./care');
const time = require('../infra/time');
const { describeError } = require('../infra/errors');

/**
 * 主动搭话的内容：问她一句「在干啥 / 累不累」。
 * 演示模式（没 Key）直接用内置台词，省得等模型；有 Key 就带着最近聊天生成，避免每次同一句。
 */
async function careForChat(runtime, chatId, { groupIdle = false } = {}) {
  const personaCfg = runtime.config.persona || {};
  const contact = runtime.contacts?.get?.(chatId);
  const isGroup = groupIdle || /@chatroom$/i.test(chatId) || contact?.isGroup === true;
  const name = isGroup ? (contact?.name || '群友们') : String(personaCfg.ownerName || '主人');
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
    const { system, user } = isGroup ? {
      system: [
        `你叫${personaCfg.name || '鲸鲸'}，性格：${String(personaCfg.personality || '').slice(0,500)}。`,
        `你在群聊「${name}」里。${groupIdle ? '群里安静了一段时间，' : ''}现在是你主动开一个轻松话题。`,
        '这不是回应新消息，没有人刚刚@你或叫你。不要假装有人刚提问，也不要催大家回复。',
        '最近聊天仅供参考，可能已经过时；可以自然开启新话题，不要生硬续接几小时前的问答。',
        '面向整个群，不把群友当成私聊主人，不点名、不@任何人、不追问隐私。',
        '只发一句轻松自然的话，15~40字；不自我介绍，不提定时任务或冷场检测，不解释触发原因。',
        '避免重复最近用过的开场。只输出消息正文。',
      ].join('\n'),
      user: `当前小时：${hour}。\n${recent.length ? '之前的群聊：\n'+recent.slice(-8).join('\n') : '没有可参考的近期群聊。'}\n之前主动开场：\n${recentCare.join('\n')}`,
    } : care.buildCarePrompt({ persona: personaCfg, recent, recentCare, name, hour });
    const raw = await runtime.llm.complete({ system, turns: [{ role: 'user', content: user }] });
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
