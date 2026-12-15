'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');

test('engine.py：视频号卡片装死不接话（UIA 卡死的触发面）', () => {
  const py = require('./helpers/bridge-source');
  assert.match(py, /finderfeed/, '要认视频号卡片的 XML');
  assert.match(py, /收到视频号卡片，装死/, '视频号卡片不识别不回，避免拉起视频号窗口');
  // 仍要保留普通链接分享的处理
  assert.match(py, /分享了一个链接/);
});
