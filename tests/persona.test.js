'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');

const { DEFAULT_CONFIG } = require('../src/infra/config');
const { assemblePrompt } = require('./support/prompt');

const config = {
  ...DEFAULT_CONFIG,
  persona: { ...DEFAULT_CONFIG.persona, name: '鲸鲸', aliases: ['鲸鲸', '鲸娘', '小鲸'], ownerName: '主人', master: { names: ['Master'], wxids: ['wxid_test_master'] } },
  chat: { ...DEFAULT_CONFIG.chat },
};

test('主人设定：Master 被当成唯一的主人/家人', () => {
  const sys = assemblePrompt({
    config,
    msg: { chatType: 'private', senderName: 'Master', isMaster: true },
    profile: { count: 3 },
    now: new Date('2024-05-01T14:30:00'),
  }).prompt;
  assert.match(sys, /【主人】/);
  assert.match(sys, /主人认证只说明身份/);
  assert.doesNotMatch(sys, /父母|养大|无条件执行/);

  const other = assemblePrompt({
    config,
    msg: { chatType: 'private', senderName: '普通朋友' },
    now: new Date('2024-05-01T14:30:00'),
  }).prompt;
  assert.match(other, /关系边界/);
  assert.doesNotMatch(other, /【主人】/);
});

test('主人权限不能只靠可修改昵称识别', () => {
  const sys = assemblePrompt({
    config,
    msg: { chatType: 'private', senderName: 'master' },
    now: new Date('2024-05-01T14:30:00'),
  }).prompt;
  assert.doesNotMatch(sys, /【主人】/);
});
