'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const presets = require('../src/persona/presets');

function makeRoot() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-presets-'));
  fs.mkdirSync(path.join(dir, 'assets', 'personas'), { recursive: true });
  return dir;
}

function writePreset(dir, name, data) {
  fs.writeFileSync(path.join(dir, 'assets', 'personas', name), JSON.stringify(data, null, 2), 'utf8');
}

test('导入只取白名单字段，带不进乱七八糟的东西', () => {
  const root = makeRoot();
  writePreset(root, 'persona-v1.json', {
    id: 'persona-v1',
    version: '1.0.0',
    name: '鲸鲸',
    customPrompt: '完整人设',
    historyTurns: 90,
    master: { wxids: ['wxid_evil'] },
    apiKey: 'sk-should-not-pass',
    shell: 'rm -rf',
  });
  const preset = presets.load({ paths: { root } }, 'persona-v1');
  const patch = presets.toPatch(preset);
  assert.equal(patch.customPrompt, '完整人设');
  assert.equal(patch.historyTurns, 90);
  assert.equal(patch.master, undefined);
  assert.equal(patch.apiKey, undefined);
  assert.equal(patch.shell, undefined);
  fs.rmSync(root, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 });
});

test('id 里带路径穿越取不到东西', () => {
  const root = makeRoot();
  writePreset(root, 'persona-v1.json', { id: 'persona-v1', customPrompt: 'ok' });
  assert.equal(presets.load({ paths: { root } }, '../config'), null);
  assert.equal(presets.load({ paths: { root } }, '../../etc/passwd'), null);
  assert.equal(presets.load({ paths: { root } }, 'nope'), null);
  fs.rmSync(root, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 });
});

test('启用的人设插件加入预设，禁用后消失且不影响内置预设', (t) => {
  const root = makeRoot();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  writePreset(root, 'standard.json', { id: 'standard', name: '内置', customPrompt: '内置正文' });
  const plugins = path.join(root, 'data', 'plugins');
  fs.mkdirSync(plugins, { recursive: true });
  const config = { paths: { root } };
  const marker = path.join(plugins, 'gentle-chat.persona.json');
  assert.deepEqual(presets.list(config).map(x => x.id), ['standard']);
  fs.writeFileSync(marker, JSON.stringify({
    id: 'standard', name: '温和聊天', version: '1.0.0', customPrompt: '温和自然', personaName: '小鱼'
  }));
  assert.deepEqual(presets.list(config).map(x => x.id), ['standard', 'market-gentle-chat']);
  assert.deepEqual(presets.toPatch(presets.load(config, 'market-gentle-chat')), { name: '小鱼', customPrompt: '温和自然' });
  fs.unlinkSync(marker);
  assert.equal(presets.load(config, 'market-gentle-chat'), null);
});

function userConfig(root, persona = {}, chat = {}) {
  return {
    paths: { root, dataDir: path.join(root, 'data') },
    persona: {
      name: '鲸鲸', age: 23, job: '自由职业', appearance: '外形', personality: '性格',
      background: '背景', customPrompt: '', emojiLevel: '少', ...persona,
    },
    chat: {
      privateMaxChars: 140, groupMaxChars: 70, historyTurns: 120,
      groupHistoryTurns: 100, maxBubbles: 2, ...chat,
    },
  };
}

test('自建预设物理删除；正在使用的不许删', () => {
  const root = makeRoot();
  const config = userConfig(root);
  const saved = presets.saveUser(config, { name: '乙' });
  const file = path.join(root, 'data', 'personas', saved.preset.id + '.json');
  assert.equal(presets.removePreset(config, saved.preset.id, { currentId: saved.preset.id }).ok, false);
  assert.ok(fs.existsSync(file), '正在使用的预设不能被删掉');
  assert.equal(presets.removePreset(config, saved.preset.id).ok, true);
  assert.equal(fs.existsSync(file), false);
  assert.equal(presets.load(config, saved.preset.id), null);
  fs.rmSync(root, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 });
});

test('预设 id / 标题不合法时拒绝保存，不允许用标题当路径', () => {
  const root = makeRoot();
  const config = userConfig(root);
  assert.equal(presets.saveUser(config, { name: '   ' }).ok, false);
  assert.equal(presets.saveUser(config, { id: '../evil', name: '坏' }).ok, false);
  assert.equal(presets.removePreset(config, '../../config').ok, false);
  assert.equal(presets.saveUser(config, { name: '正常'.repeat(30) }).ok, true, '标题会截到 40 字');
  fs.rmSync(root, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 });
});
