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
