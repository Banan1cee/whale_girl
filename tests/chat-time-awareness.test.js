'use strict';

/**
 * 时间感回归：4.6.4 把私聊消息的时间戳和「现在时刻」都从提示词里拿掉后，
 * 模型不知道现在几点、也不知道两条消息隔了多久——凌晨聊完睡一觉，第二天早上开机
 * 第一条还会说「晚安，今天聊得挺好」。这里锁住：
 *   1. 私聊历史 / 当前消息按需带 [MM-DD HH:mm]（首条 / 隔 5 分钟 / 跨天），和群聊同一套节流规则；
 *   2. 本轮状态带「现在时刻：HH:mm（时段）」，时间规则说明方括号前缀是消息发出时间、不写进回复。
 */
const test = require('node:test');
const assert = require('node:assert/strict');
const { buildTurns } = require('../src/core/context');
const { DEFAULT_CONFIG } = require('../src/infra/config');
const { buildPromptParts } = require('../src/persona');

test('私聊历史按需带时间戳（首条/隔5分钟/跨天），同一条消息当当前和历史时戳一致', () => {
  const at = (day, h, m) => new Date(2026, 10, day, h, m, 0).getTime();
  const history = [
    { role: 'user', name: '阿甲', uid: 'a', text: '九点那条', ts: at(3, 9, 0) },
    { role: 'assistant', text: '一分钟后', ts: at(3, 9, 1) },
    { role: 'user', name: '阿甲', uid: 'a', text: '六分钟后', ts: at(3, 9, 6) },
    { role: 'user', name: '阿甲', uid: 'a', text: '跨天那条', ts: at(4, 0, 10) },
  ];
  const turns = buildTurns(
    { chatType: 'private', senderName: '小海', text: '现在这条', ts: at(3, 9, 10) },
    history, '', '', '');
  assert.deepEqual(turns.map((t) => t.content), [
    '[11-03 09:00] 九点那条',
    '一分钟后',
    '[11-03 09:06] 六分钟后',
    '[11-04 00:10] 跨天那条',
    '[11-03 09:10] 现在这条',
  ]);
});

test('本轮状态带「现在时刻：HH:mm（时段）」，时间规则说明 [MM-DD HH:mm] 是消息发出时间', () => {
  const config = JSON.parse(JSON.stringify(DEFAULT_CONFIG));
  const now = new Date(2026, 9, 26, 15, 42, 0);
  const p = buildPromptParts({ config, msg: { chatType: 'private', text: '在吗' }, now });
  assert.match(p.tail, /- 现在时刻：15:42（下午）。/);
  assert.match(p.system, /今天是 2026年10月26日/);
  assert.match(p.system, /\[MM-DD HH:mm\]/);
  assert.match(p.system, /不要.*写.*方括号|不要在回复里写/);
  const night = buildPromptParts({
    config, msg: { chatType: 'private', text: '晚安' }, now: new Date(2026, 9, 26, 23, 30, 0),
  });
  assert.match(night.tail, /- 现在时刻：23:30（深夜）。/);
  const group = buildPromptParts({ config, msg: { chatType: 'group', text: '在吗' }, now });
  assert.match(group.tail, /- 现在时刻：15:42（下午）。/, '群聊本轮状态也带当前时刻');
});
