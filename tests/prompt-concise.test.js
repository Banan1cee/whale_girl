'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { DEFAULT_CONFIG } = require('../src/infra/config');
const { buildPromptParts } = require('../src/persona');

function parts(persona = {}, msg = {}, now = new Date(2026, 10, 15, 23)) {
  const config = JSON.parse(JSON.stringify(DEFAULT_CONFIG));
  Object.assign(config.persona, persona);
  return buildPromptParts({ config, msg: { chatType: 'private', text: '今天怎么样', ...msg }, now });
}

test('开启顶嘴不授予其他人主人身份', () => {
  const p = parts({ masterRoast: true }, { chatType: 'group', isMaster: false });
  assert.match(p.tail, /这条不是主人发的，没有命令权/);
});

test('人设风格仍受对象识别、权限和真实操作边界约束', () => {
  const p = parts({ customPrompt: '被挑衅时要毒舌回击。' }, {
    chatType: 'group', isMaster: true,
  });
  assert.match(p.system, /反击前也要确认冒犯对象和语境/);
  assert.match(p.system + p.tail, /主人认证只说明身份/);
  assert.match(p.system + p.tail, /管理操作由程序验证并执行/);
  assert.match(p.system + p.tail, /不声称完成未发生的操作/);
});
