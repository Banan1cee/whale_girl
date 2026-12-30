'use strict';

/**
 * 「热激活 UIA 失败」的可诊断性：桥接要把原因说清楚，并提供一个只读诊断工具。
 * 背景：这句日志有三种完全不同的原因（枚举不到 Weixin.dll / 版本不支持 / 校验失败），
 * 光看一句没法修，所以固定下来。
 */
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const bridge = require('./helpers/bridge-source');
const diagPath = path.join(root, 'scripts', 'tools', 'uia-diag.py');

test('桥接预热失败时会解释属于哪一类原因', () => {
  assert.match(bridge, /def explain_uia_failure/, '要有专门的解释函数');
  assert.match(bridge, /原因A/, '枚举不到 Weixin.dll');
  assert.match(bridge, /原因B/, '版本不支持');
  assert.match(bridge, /原因C/, '补丁写了但校验失败');
  assert.match(bridge, /explain_uia_failure\(\)/, '预热失败时要调用它');
});

test('诊断工具只读核对指定客户端的会话树，版本信息仅辅助排查', () => {
  assert.ok(fs.existsSync(diagPath), '缺少 scripts/tools/uia-diag.py');
  const tool = fs.readFileSync(diagPath, 'utf8');
  assert.match(tool, /QACCESSIBLE_ACTIVE_RVA_BY_VERSION/, '要能读库内置版本表');
  assert.match(tool, /--probe/, '保留旧命令的只读兼容入口');
  assert.doesNotMatch(tool, /_hot_activate_accessibility|ensure_materialized|_qaccessible_candidate_rvas/);
  assert.match(tool, /非 ASCII/, '要能提示中文路径这个坑');
  assert.match(tool, /ffmpeg/, '顺手报一下 ffmpeg（看图要用）');
  assert.match(tool, /account_window_candidates\(win32gui, win32process, handles, pending\)/, '复用主窗标题、进程和尺寸规则');
  assert.match(tool, /confirmed_main_windows\(win32gui, matches, pending\)/, '备用窗口须核对主窗聊天控件');
  assert.match(tool, /tree_state\(hwnd, .*account_window=True\)/, '成功需要可读的会话控件');
});
