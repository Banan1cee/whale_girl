'use strict';

const sessionState = require('../../core/sessionState');
const addressing = require('../../core/addressing');

// 只有完整指令能改变会话状态。引用、翻译和讨论中的片段不应令全群静默。
const DISMISS = /^(?:麻烦你?|请你?)?(?:你可以走了|你走吧|先退下|退下|下去|走吧|走了|快走|行了你走吧|滚|滚蛋|滚开|滚出去|你滚|爬|爬开|走开|走远点|一边去|一边凉快去|哪凉快哪待着|消失|去忙你的|忙你的去|你先去忙|别在这|别在这碍眼|别烦我|别烦了|少说两句|别说了|闭嘴|安静(?:一?点)?|别吵|不需要你|不用你|没你事儿?|没问你|不关你事|别接话|这里没你事)(?:吧|啊|呀|了|嘛|哦)*$/;
const LEAVE = /^(?:没你事儿?|不用你|一边去)了?[，,、\s]*(?:快走|走了|走吧|散了|退下吧?)$/;

function dismissReply(bot, { msg, text, isGroup, isMaster, atMe, state, nowMs, key }) {
  let ask = String(text || '').trim();
  // 桥接知道刚换的新昵称时，配置里的称呼可能还没同步。
  if (atMe || msg.replyToBot) ask = ask.replace(/^[@＠][^\s]+\s+/, '');
  ask = ask.replace(/^[\s，,。.!！~～、]+|[\s，,。.!！~～、…]+$/g, '');
  if (!ask) return null;
  const names = addressing.herNames(bot, msg).map(name => name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'));
  const targets = ['她', '它', '机器人', ...names].join('|');
  const directed = new RegExp('^(?:请)?(?:让|叫|把|喊|请)(?:' + targets +
    ')(?:赶紧|快点|马上)?(?:滚|滚蛋|滚开|滚出去|爬|走开|消失|退下|下去|闭嘴|安静|别说话|少说话|别接话|别插嘴|别吵|歇着|赶走)(?:吧|啊|呀|了)?$').test(ask);
  if (!directed && !(DISMISS.test(ask) || LEAVE.test(ask))) return null;
  if (isGroup && !directed && !isMaster && !atMe && !msg.replyToBot) return null;

  sessionState.clearEngagement(state);
  state.dismissedAt = nowMs;
  const minutes = Math.max(1, Number(bot.config.group.silentMinutes) || 10);
  state.silentUntil = nowMs + minutes * 60000;
  if (!isMaster) return { action: 'ignore', reason: 'dismissed', key, msg, atMe };
  const canned = isGroup ? '已暂停群聊回复 ' + minutes + ' 分钟。' : '好，先不打扰了。';
  return { action: 'reply', key, msg, atMe, canned, reason: 'dismissed' };
}

// 群里只提示查询渠道，账号信息只在已认证主人的私聊中返回。
function cannedReply({ msg, text, isGroup, isMaster, atMe, key }) {
  if (isGroup && !atMe) return null;
  const ask = String(text || '').trim();
  if (!/^(?:请问[，, ]*)?我的?微信(?:号)?是?(?:多少|啥|什么)(?:呀|啊|呢)?[?？。！!]*$/.test(ask)) return null;
  const canned = !isMaster ? '仅限已绑定的主人查询。'
    : isGroup ? '请在私聊中查询。' : '你的微信内部 ID 是 ' + msg.senderId;
  return { action: 'reply', key, msg, atMe, canned, reason: 'self_wxid' };
}

module.exports = { cannedReply, dismissReply };
