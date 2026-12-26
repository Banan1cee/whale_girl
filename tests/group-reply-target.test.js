'use strict';

/**
 * 群聊历史里的回复对象和独立时间字段：
 * 机器人历史回复被第三人引用时，模型必须能分清「引用了机器人」和「机器人当时回给谁」。
 */
const test = require('node:test');
const assert = require('node:assert/strict');
const { buildTurns } = require('../src/core/context');

const CHAT = 'book-club-01';
const T0 = new Date(2026, 10, 3, 9, 0, 0).getTime();

function groupMsg(extra = {}) {
  return {
    chatType: 'group', chatId: CHAT, botName: '小书童',
    senderId: 'u-zhang', senderName: '张读者',
    text: '这本书第三章怎么看', ts: T0 + 600000,
    ...extra,
  };
}

function history() {
  return [
    { role: 'user', uid: 'u-zhang', name: '张读者', text: '我读完《山间书店》第三章了', ts: T0 },
    { role: 'user', uid: 'u-li', name: '李读者', text: '我也读了，想问下作者为什么写雨天', ts: T0 + 60000 },
    { role: 'assistant', replyToUserId: 'u-zhang', text: '第三章的雨天是为了衬托店主的等待', ts: T0 + 300000 },
    { role: 'user', uid: 'u-wang', name: '王读者', text: '明天书店附近的天气会放晴吗', ts: T0 + 600000 },
  ];
}

function parseLines(content) {
  const start = content.indexOf('【按时间排序的历史】\n');
  const end = content.indexOf('\n【当前需要回应的消息】\n');
  assert.ok(start >= 0 && end > start, '群聊正文应包含历史区和当前消息区');
  return content.slice(start + '【按时间排序的历史】\n'.length, end).split('\n').map((line) => JSON.parse(line));
}

function parseCurrent(content) {
  const marker = '\n【当前需要回应的消息】\n';
  const at = content.indexOf(marker);
  assert.ok(at >= 0);
  const rest = content.slice(at + marker.length);
  let depth = 0;
  let end = 0;
  for (; end < rest.length; end += 1) {
    if (rest[end] === '{') depth += 1;
    else if (rest[end] === '}') {
      depth -= 1;
      if (depth === 0) { end += 1; break; }
    }
  }
  return JSON.parse(rest.slice(0, end));
}

test('机器人历史回复带出与已有参与者标签一致的回复对象，不泄露原始 id', () => {
  const msg = groupMsg({
    replyToName: '小书童（机器人）',
    replyToBot: true,
    text: '它刚才说的雨天，是不是我记混了？',
  });
  const content = buildTurns(msg, history()).map((t) => t.content).join('\n');
  const rows = parseLines(content);
  assert.equal(rows.length, 4);
  const zhang = rows[0]['发言人'];
  const botReply = rows[2];
  assert.equal(botReply['回复对象'], zhang, '机器人那条应明确回给张读者');
  assert.equal(botReply['引用对象'], undefined, '回复对象不是引用对象');
  assert.ok(!JSON.stringify(content).includes('u-zhang'), '不能输出原始 id');
  assert.ok(!JSON.stringify(content).includes('wxid_'), '不能输出原始 id');
  assert.match(content, /「引用对象」是被引用发言者，「回复对象」是这条回复明确发给的人/);
  const current = parseCurrent(content);
  assert.equal(current['引用对象'], '小书童（机器人）');
  assert.equal(current['回复对象'], undefined, '当前消息的引用不应被伪造为回复对象');
});

test('回复对象匹配不到历史参与者时不编造，且引用与回复分别保留', () => {
  const rows = parseLines(buildTurns(groupMsg({
    senderId: 'u-wang',
    text: '它刚才说的那段，我引用的是机器人',
    replyToName: '小书童（机器人）',
  }), [
    { role: 'user', uid: 'u-zhang', name: '张读者', text: '我读完《山间书店》第三章了', ts: T0 },
    { role: 'assistant', replyToUserId: 'u-unknown', text: '雨天是为了衬托店主的等待', ts: T0 + 60000 },
  ]).map((t) => t.content).join('\n'));
  assert.equal(rows[1]['回复对象'], undefined, '匹配不到目标就不能编造');
});

test('历史消息带独立时间字段，第一行和当前 JSON 均可解析，私聊不受影响', () => {
  const content = buildTurns(groupMsg(), history()).map((t) => t.content).join('\n');
  const rows = parseLines(content);
  assert.equal(rows[0]['时间'], '11-03 09:00');
  assert.equal(rows[1]['时间'], undefined, '未跨过节流间隔就省略时间');  assert.equal(rows[2]['时间'], undefined, '未跨过节流间隔就省略时间');
  assert.equal(rows[3]['时间'], '11-03 09:10');
  assert.equal(parseCurrent(content)['时间'], undefined, '与上一条同分钟就省略时间');
  const later = buildTurns(groupMsg({ ts: T0 + 900000 }), history()).map((t) => t.content).join('\n');
  assert.equal(parseCurrent(later)['时间'], '11-03 09:15', '当前消息跨过间隔后独立解析且带时间');
  assert.doesNotMatch(content, /^\[\d{2}-\d{2} \d{2}:\d{2}\] /m, '时间不拼在行首');

  const privateMsg = { chatType: 'private', senderId: 'u-zhang', text: '现在', ts: T0 + 600000 };
  const privateTurns = buildTurns(privateMsg, history(), '', '', '');
  assert.equal(privateTurns.length, 5);
  assert.equal(privateTurns.at(-1).content, '现在');
  assert.doesNotMatch(JSON.stringify(privateTurns), /回复对象|引用对象|时间/);
});
