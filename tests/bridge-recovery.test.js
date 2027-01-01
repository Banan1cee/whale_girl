'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

// 没有 Windows Python 依赖的环境也能检查调用顺序。切窗、标题改变及草稿变化
// 的行为回归由 test_keyboard_send_guard.py 用模拟桌面执行实际发送函数。
function method(file, name) {
  const source = fs.readFileSync(path.join(__dirname, '..', 'bridge', file), 'utf8');
  const parts = source.split(`\n    def ${name}(`);
  assert.equal(parts.length, 2, `${file} 必须有唯一的 ${name}`);
  return parts[1].split(/\n(?=\S|    \S)/, 1)[0];
}

test('键盘兜底必须先核对会话，防发错人', () => {
  const identity = method('window_mixin.py', '_require_chat_identity');
  assert.match(identity, /cur = u\.current_chat\(\)/, '从 UIA 读取当前会话');
  assert.match(identity, /except Exception[^\n]*\n\s*cur = ''/, '读取失败必须丢弃旧标题');
  assert.match(identity, /chat_identity_fact\(cur, keys, operation\.target_username/, '核对目标身份');
  assert.match(identity, /G\.log\([^\n]*拒绝发送/);
  assert.match(identity, /if lvl is None:\s+raise G\.ChatIdentityError/, '无法确认目标时停止');

  const body = method('sender_mixin.py', 'keyboard_send');
  const check = body.indexOf('chat = self._require_chat_identity(guard.uia, chat_display_name, aliases,');
  const edit = body.indexOf('guard.composer(chat)');
  const write = body.indexOf('guard.write_clipboard(text)');
  const paste = body.indexOf("guard.tap(ord('V'), lambda: guard.composer(chat), paste=text");
  const submit = body.indexOf('guard.tap(win32con.VK_RETURN, lambda: guard.composer(chat, text))');
  assert.ok(check >= 0 && check < edit && edit < write && write < paste && paste < submit,
    '核对会话和空输入框后才写入正文，粘贴及回车前都要重新核对');
});

test('键盘粘贴和回车时重新核对当前会话、草稿及焦点', () => {
  const edit = method('keyboard_guard.py', 'edit');
  assert.match(edit, /_input_title\(edit\.Name\) != chat or self\.uia\.current_chat\(\) != chat\):\s+raise KeyboardStopped/);
  assert.match(edit, /runtime_id = tuple\(edit\.GetRuntimeId\(\) or \(\)\)[\s\S]*self\._composer_key not in \(None, \(chat, runtime_id\)\):\s+raise KeyboardStopped/);
  const read = method('keyboard_guard.py', 'read_composer');
  assert.match(read, /edit = self\.edit\(chat\)\s+value = control_value\(edit\)[\s\S]*return self\.edit\(chat\), value/);
  const composer = method('keyboard_guard.py', 'composer');
  assert.match(composer, /self\.read_composer\(chat\)[\s\S]*is_blank\(value\)[\s\S]*matches_text\(value, expected\)[\s\S]*raise KeyboardStopped[\s\S]*self\.focus\(edit\)/);
  const tap = method('keyboard_guard.py', 'tap');
  assert.match(tap, /control = verify\(\)[\s\S]*VK_CONTROL, 0, 0, 0[\s\S]*verify\(\) is None[\s\S]*keybd_event\(vk, 0, 0, 0\)/);
});
