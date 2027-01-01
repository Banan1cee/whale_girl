'use strict';

/**
 * 时间感回归：4.6.4 把私聊消息的时间戳和「现在时刻」都从提示词里拿掉后，
 * 模型不知道现在几点、也不知道两条消息隔了多久——凌晨聊完睡一觉，第二天早上开机
 * 第一条还会说「晚安，今天聊得挺好」。这里锁住：
 *   1. 私聊历史 / 当前消息按需带 [MM-DD HH:mm]（首条 / 隔 5 分钟 / 跨天），和群聊同一套节流规则；
 *   2. 本轮状态带「现在时刻：HH:mm（时段）」，时间规则说明方括号前缀是消息记录时间、不写进回复。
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

test('本轮状态带「现在时刻：HH:mm（时段）」，时间规则说明 [MM-DD HH:mm] 是消息记录时间', () => {
  const config = JSON.parse(JSON.stringify(DEFAULT_CONFIG));
  const now = new Date(2026, 9, 26, 15, 42, 0);
  const p = buildPromptParts({ config, msg: { chatType: 'private', text: '在吗' }, now });
  assert.match(p.tail, /- 现在时刻：15:42（下午）。/);
  assert.match(p.system, /今天是 2026年10月26日/);
  assert.match(p.system, /\[MM-DD HH:mm\]/);
  assert.match(p.system, /消息的记录时间/);
  assert.match(p.system, /不要.*写.*方括号|不要在回复里写/);
  const night = buildPromptParts({
    config, msg: { chatType: 'private', text: '晚安' }, now: new Date(2026, 9, 26, 23, 30, 0),
  });
  assert.match(night.tail, /- 现在时刻：23:30（深夜）。/);
  const group = buildPromptParts({ config, msg: { chatType: 'group', text: '在吗' }, now });
  assert.match(group.tail, /- 现在时刻：15:42（下午）。/, '群聊本轮状态也带当前时刻');
});

test('时间标记不挤掉原有 1800 字正文的末尾，正文和附加状态分别保留', () => {
  const text = '甲'.repeat(1799) + '尾多';
  const ts = Date.UTC(2026, 0, 1, 9);
  const turns = buildTurns({ chatType: 'private', text, ts }, [], '记忆', '本轮', 'UTC');
  assert.equal(turns[0].content, '[01-01 09:00] ' + text.slice(0, 1800) + '\n\n记忆\n\n本轮');
});

test('无效时间不能写出空标记或影响后一条的节流计算', () => {
  const turns = buildTurns({ chatType: 'private', text: '现在', ts: Date.UTC(2026, 0, 1) },
    [{ role: 'user', text: '旧记录', ts: 1e20 }], '', '', 'UTC');
  assert.deepEqual(turns.map(t => t.content), ['旧记录', '[01-01 00:00] 现在']);
});

test('配置时区的午夜跨天，五分钟边界和本轮时刻一致，分钟变化不改变同日 system', () => {
  const config = structuredClone(DEFAULT_CONFIG);
  config.env = { ...config.env, timezone: 'Asia/Shanghai' };
  const ts = Date.UTC(2026, 0, 1, 16);
  const turns = buildTurns({ chatType: 'private', text: '本轮', ts: ts + 300000 }, [
    { role: 'user', text: '昨天', ts: ts - 60000 },
    { role: 'assistant', text: '今天', ts },
  ], '', '', config.env.timezone);
  assert.deepEqual(turns.map(t => t.content), ['[01-01 23:59] 昨天', '[01-02 00:00] 今天', '[01-02 00:05] 本轮']);
  const render = ms => buildPromptParts({ config, msg: { chatType: 'private', text: '本轮' }, now: new Date(ms) });
  const p = render(ts + 300000);
  assert.match(p.tail, /现在时刻：00:05（凌晨）/);
  assert.equal(p.system, render(ts).system);
});
