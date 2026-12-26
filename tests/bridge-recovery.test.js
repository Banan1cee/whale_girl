'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const bridge = require('./helpers/bridge-source');

/**
 * 键盘兜底是「Ctrl+F 搜索 → 回车 → 粘贴正文 → 回车」，中间不确认打开的是谁。
 * 2026-10-25 12:21 的生产日志里出现过「按键发了，但数据库里没确认到（可能发到了别的会话）」——
 * 私聊内容一旦发错人，收不回来。现在必须在粘贴正文之前核对当前会话名，
 * 核对不了就宁可这条失败。
 */
test('键盘兜底必须先核对会话，防发错人', () => {
  const fn = bridge.slice(bridge.indexOf('def keyboard_send'));
  const body = fn.slice(0, fn.indexOf('\n    def send_text', 10));
  assert.match(body, /def confirmed_target/, '要有核对函数');
  assert.match(body, /current_chat\(\)/, '用 UIA 的只读能力读当前会话名');
  assert.match(body, /为防发错人/, '不匹配要明确拒绝并写日志');
  // 顺序：先核对，再粘贴正文
  const iCheck = body.indexOf('confirmed_target()');
  const iPasteBody = body.indexOf('set_clip(text)');
  assert.ok(iCheck > 0 && iPasteBody > 0 && iCheck < iPasteBody,
    '必须先核对目标会话，再粘贴正文');
  assert.match(body, /读不到当前会话名/, '读不到会话名时也要放弃，不能盲发');
});
