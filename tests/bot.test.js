'use strict';
const { promptOf } = require('./support/prompt');

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const { Bot } = require('../src/pipeline/bot');
const { Store } = require('../src/memory/store');
const { DEFAULT_CONFIG } = require('../src/infra/config');

function makeConfig(overrides = {}) {
  const cfg = JSON.parse(JSON.stringify(DEFAULT_CONFIG));
  if (overrides.group) Object.assign(cfg.group, overrides.group);
  if (overrides.chat) Object.assign(cfg.chat, overrides.chat);
  if (overrides.memory) cfg.memory = { ...(cfg.memory || {}), ...overrides.memory };
  // 测试里固定主人和魔咒，不依赖开源默认值
  cfg.persona.master = { names: ['Master'], wxids: ['wxid_test_master'] };
  cfg.admin = { spell: 'test-spell', minutes: 30, allowAll: false };
  return cfg;
}

function makeBot({ config = makeConfig(), llm, linkReader = null } = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-bot-'));
  config.paths = { root: dir, dataDir: path.join(dir, 'data'), configFile: path.join(dir, 'config.json'), settingsFile: path.join(dir, 'data/settings.json') };
  fs.writeFileSync(config.paths.configFile, JSON.stringify(config));
  const store = new Store({ file: path.join(dir, 'store.json'), limits: config.memory });
  const mockLlm = llm || { isMock: true, model: 'mock', reload() {}, describe() { return {}; } };
  const bot = new Bot({ config, store, llm: mockLlm, logger: null, mockChunkDelayMs: 0, linkReader });
  return {
    bot,
    store,
    config,
    cleanup() {
      store.close();
      fs.rmSync(dir, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 });
    },
  };
}

const privateMsg = (text, extra = {}) => ({
  platform: 'web',
  chatId: 's1',
  chatType: 'private',
  senderId: 'u1',
  senderName: '小海',
  text,
  ...extra,
});

const groupMsg = (text, extra = {}) => ({
  platform: 'web',
  chatId: 'g1',
  chatType: 'group',
  senderId: 'u2',
  senderName: '阿螈',
  text,
  chatTitle: '深海鱼塘',
  ...extra,
});

test('单发缩写、网络用语或群里点名都交给当前角色生成，不走固定回法', async t => {
  const config = makeConfig();
  config.env.autoDetect = false;
  config.websearch.enabled = false;
  config.persona.customPrompt = '你是守塔人，喜欢谈论星空。';
  const requests = [];
  const { bot, cleanup } = makeBot({ config, llm: {
    isMock: false, describe: () => ({}),
    complete: async input => {
      if (input.purpose !== 'chat') return '{"need":false}';
      requests.push(input);
      return '星空下的灯塔依旧亮着';
    },
  } });
  t.after(cleanup);
  for (const [index, message] of [
    privateMsg('  YYDS  '), privateMsg('鲸鲸，kskbl'), privateMsg('破防'), privateMsg('典'),
    privateMsg('emo'), privateMsg('zdjd'), privateMsg('我觉得这个 yyds！'),
    groupMsg('@鲸鲸\u2005YYDS', { atMe: true }),
  ].entries()) {
    const out = await bot.handle({ ...message, chatId: 'case-' + index });
    assert.equal(requests.length, index + 1, message.text);
    assert.equal(out.reply, '星空下的灯塔依旧亮着', message.text);
    assert.ok(requests.at(-1).system.includes(config.persona.customPrompt));
    assert.doesNotMatch(JSON.stringify(requests.at(-1).turns), /【网络词库】|永远的神|开始看比赛了|情绪低落/);
  }
});

test('复读重写保留当前人设与事实边界，不强制模型表态或增加新信息', async t => {
  const config = makeConfig();
  config.persona.customPrompt = '说话节制，对陌生人使用敬语。';
  config.env.autoDetect = false;
  config.websearch.enabled = false;
  const systems = [];
  const { bot, cleanup } = makeBot({ config, llm: {
    isMock: false, describe: () => ({}),
    complete: async ({ system, purpose }) => {
      if (purpose !== 'chat') return '{"need":false}';
      systems.push(system);
      return systems.length === 1 ? '山风吹过旧城' : '城里的风很凉吧';
    },
  } });
  t.after(cleanup);
  const result = await bot.handle(privateMsg('山风吹过旧城'));
  assert.equal(result.reply, '城里的风很凉吧');
  assert.equal(systems.length, 2);
  assert.ok(systems[1].startsWith(systems[0]));
  assert.ok(systems[0].includes(config.persona.customPrompt));
  assert.match(systems[1], /重写要求/);
  assert.doesNotMatch(systems[1], /给出新的信息|明确态度|不合格/);
});

test('群里 @ 她也不会执行旧的斜杠命令', async () => {
  const { bot, cleanup } = makeBot();
  const natural = await bot.decide(groupMsg('安静'));
  assert.equal(natural.action, 'ignore'); // 没叫她，不理会
  const slash = await bot.decide(groupMsg('/help'));
  assert.notEqual(slash.action, 'command');
  assert.equal(slash.commandType, undefined);
  const reset = await bot.decide(groupMsg('/reset'));
  assert.notEqual(reset.action, 'command');
  cleanup();
});

test('魔咒：主人输入才生效，其他人输入无效', async () => {
  const { bot, cleanup } = makeBot();
  const denied = await bot.decide(privateMsg('test-spell', { senderName: '路人甲', senderId: 'u999' }));
  assert.equal(denied.action, 'reply', '非主人魔咒按普通对话处理');
  assert.equal(denied.commandType, undefined);
  assert.equal(bot.store.getState(denied.key).adminUntil || 0, 0);
  assert.doesNotMatch(JSON.stringify(denied.msg), /test-spell/);
  assert.match(JSON.stringify(denied.turns), /已隐藏/);
  assert.doesNotMatch(JSON.stringify(denied.turns), /test-spell/);
  assert.doesNotMatch(promptOf(denied), /test-spell/);
  assert.doesNotMatch(JSON.stringify(bot.store.messages(denied.key, 20)), /test-spell/);

  const ok = await bot.decide(privateMsg('test-spell', { platform: 'wechat', contentSource: 'text', senderName: 'Master', senderId: 'wxid_test_master' }));
  assert.equal(ok.action, 'command');
  assert.equal(ok.commandType, 'admin_spell');
  assert.match(ok.text, /管理员魔咒已生效（30 分钟内有效）/);
  assert.match(ok.text, /改名 <新名字>/);
  assert.match(ok.text, /禁言 群名/);
  assert.match(ok.text, /重置记忆/);
  assert.match(ok.text, /退出管理/);
  assert.ok(bot.store.getState(ok.key).adminUntil > Date.now());
  const texts = bot.store.messages(ok.key, 20).map((m) => m.text).join('|');
  assert.doesNotMatch(texts, /test-spell/, '魔咒不应留在记忆里');

  // 「管理帮助」回同一份命令清单
  const help = await bot.decide(privateMsg('管理帮助', { platform: 'wechat', contentSource: 'text', senderName: 'Master', senderId: 'wxid_test_master' }));
  assert.equal(help.commandType, 'admin');
  assert.match(help.text, /改名 <新名字>/);
  assert.match(help.text, /禁言 群名/);
  assert.match(help.text, /退出管理/);
  cleanup();
});

test('管理员命令：状态 / 演示模式 / 主动接话 / 退出管理', async () => {
  const { bot, config, cleanup } = makeBot();
  const master = (text) => privateMsg(text, { platform: 'wechat', contentSource: 'text', senderName: 'Master', senderId: 'wxid_test_master' });
  await bot.decide(master('test-spell'));

  const st1 = await bot.decide(master('状态'));
  assert.equal(st1.action, 'command');
  assert.equal(st1.commandType, 'admin');
  assert.match(st1.text, /管理员在线/);

  const st2 = await bot.decide(master('演示模式 开'));
  assert.match(st2.text, /演示模式已打开/);

  const st3 = await bot.decide(master('群聊主动接话 开'));
  assert.equal(config.group.freeChat, true);
  assert.match(st3.text, /已打开/);

  const st4 = await bot.decide(master('退出管理'));
  assert.match(st4.text, /已关闭/);
  assert.equal(bot.store.getState(st4.key).adminUntil, 0);

  // 退出管理后必须重新发送魔咒，主人身份本身不再直接放行
  const normal = await bot.decide(master('状态'));
  assert.equal(normal.commandType, 'admin_hint');
  const chat = await bot.decide(master('在干嘛呢'));
  assert.equal(chat.action, 'reply');
  cleanup();
});

test('管理员权限过期会失效，非主人不能用管理命令', async () => {
  const { bot, cleanup } = makeBot();
  const master = (text) => privateMsg(text, { platform: 'wechat', contentSource: 'text', senderName: 'Master', senderId: 'wxid_test_master' });
  const ok = await bot.decide(master('test-spell'));

  // 同一个聊天里，别人发「状态」不会拿到管理员回复
  const other = await bot.decide(privateMsg('状态', { senderName: '路人甲', senderId: 'u999' }));
  assert.notEqual(other.commandType, 'admin');

  // 计时器过期后，主人也要重新验证魔咒
  bot.store.getState(ok.key).adminUntil = Date.now() - 1000;
  const expired = await bot.decide(master('状态'));
  assert.equal(expired.commandType, 'admin_hint');
  await bot.decide(master('test-spell'));
  assert.equal((await bot.decide(master('状态'))).commandType, 'admin');
  cleanup();
});

test('改名和记忆清理都要先过魔咒，改名后提示词用新名字', async () => {
  const { bot, config, store, cleanup } = makeBot();
  const master = (text) => privateMsg(text, { platform: 'wechat', contentSource: 'text', senderName: 'Master', senderId: 'wxid_test_master' });

  // 没验证魔咒：改名和清记忆都不执行
  const denied = await bot.decide(master('改名 小鱼'));
  assert.equal(denied.commandType, 'admin_hint');
  assert.equal(config.persona.name, '鲸鲸');
  await bot.decide(master('在吗'));
  assert.ok(store.sessions.size > 0);
  const deniedReset = await bot.decide(master('重置记忆'));
  assert.equal(deniedReset.commandType, 'admin_hint');
  assert.ok(store.sessions.size > 0, '没验证魔咒不能清记忆');

  await bot.decide(master('test-spell'));
  const renamed = await bot.decide(master('改名 小鱼'));
  assert.equal(renamed.action, 'command');
  assert.match(renamed.text, /小鱼/);
  assert.equal(config.persona.name, '小鱼');
  const next = await bot.decide(master('在吗'));
  assert.match(next.system, /你现在的名字是「小鱼」/);

  // 名字只是停用词/语气词时不乱改
  const bad = await bot.decide(master('改名了'));
  assert.equal(bad.commandType, 'rename_invalid');
  assert.equal(config.persona.name, '小鱼');

  // 非主人发同样命令不生效
  const other = await bot.decide(privateMsg('改名 阿猫', { senderName: '路人甲', senderId: 'u999' }));
  assert.notEqual(other.commandType, 'admin');
  assert.equal(config.persona.name, '小鱼');

  // 重置记忆只清当前会话，清空所有记忆清全部
  await bot.decide(privateMsg('在吗', { chatId: 'c2', senderId: 'u2' }));
  const before = store.sessions.size;
  assert.ok(before >= 2);
  const one = await bot.decide(master('重置记忆'));
  assert.match(one.text, /这个聊天/);
  assert.ok(store.sessions.size < before, '只清当前会话');
  await bot.decide(privateMsg('在吗', { chatId: 'c3', senderId: 'u3' }));
  assert.ok(store.sessions.size > 0);
  const all = await bot.decide(master('清空所有记忆'));
  assert.match(all.text, /所有聊天/);
  assert.equal(store.sessions.size, 0);
  cleanup();
});

test('未配置魔咒时，主人也不能用管理命令', async () => {
  const { bot, config, cleanup } = makeBot();
  config.admin.spell = '';
  const r = await bot.decide(privateMsg('别在鼠标群说话', { platform: 'wechat', contentSource: 'text', senderName: 'Master', senderId: 'wxid_test_master' }));
  assert.equal(r.commandType, 'admin_hint');
  assert.match(r.text, /还没有配置管理员魔咒/);
  assert.deepEqual(config.group.mutedGroups, []);

  // 普通人说同样的话：同样不执行
  const other = await bot.decide(privateMsg('别在键盘群说话', { senderName: '路人甲', senderId: 'u999' }));
  assert.notEqual(other.commandType, 'admin');
  assert.deepEqual(config.group.mutedGroups, []);
  cleanup();
});

test('群禁言魔咒只给同一个微信私聊里的主人，并在 30 分钟后失效', async t => {
  const { bot, config, cleanup } = makeBot();
  t.after(cleanup);
  let now = Date.now();
  bot.now = () => new Date(now);
  const owner = (text, extra = {}) => privateMsg(text, {
    platform: 'wechat', contentSource: 'text', senderName: 'Master', senderId: 'wxid_test_master', ...extra,
  });
  assert.equal((await bot.decide(owner('禁言 测试群'))).commandType, 'admin_hint');
  assert.notEqual((await bot.decide(owner('test-spell', { chatType: 'group' }))).commandType, 'admin_spell');
  assert.notEqual((await bot.decide(owner('test-spell', { platform: 'web' }))).commandType, 'admin_spell');
  assert.notEqual((await bot.decide(owner('test-spell', { senderId: 'guest' }))).commandType, 'admin_spell');
  assert.equal((await bot.decide(owner('test-spell'))).commandType, 'admin_spell');
  assert.equal((await bot.decide(owner('禁言 测试群', { chatId: 'another-chat' }))).commandType, 'admin_hint');
  assert.equal((await bot.decide(owner('禁言 测试群', { senderId: 'guest' }))).commandType, undefined);
  assert.equal((await bot.decide(owner('禁言 测试群'))).commandType, 'admin');
  assert.deepEqual(config.group.mutedGroups, ['测试群']);
  const otherGroup = await bot.decide(groupMsg('@鲸鲸 在吗', { chatTitle: '测试讨论群', atMe: true }));
  assert.notEqual(otherGroup.reason, 'muted_group');
  now += 30 * 60_000;
  assert.equal((await bot.decide(owner('解除禁言 测试群'))).commandType, 'admin_hint');
  assert.deepEqual(config.group.mutedGroups, ['测试群']);
  await bot.decide(owner('test-spell'));
  assert.equal((await bot.decide(owner('解除禁言 测试群'))).commandType, 'admin');
  assert.deepEqual(config.group.mutedGroups, []);
  config.admin.spell = 'test-spell-updated';
  assert.equal((await bot.decide(owner('禁言 测试群'))).commandType, 'admin_hint');
  await bot.decide(owner('test-spell-updated'));
  await bot.decide(owner('退出管理'));
  assert.equal((await bot.decide(owner('禁言 测试群'))).commandType, 'admin_hint');
});

test('普通人把昵称改成主人名也不能提权', async () => {
  const { bot, cleanup } = makeBot();
  const stranger = (text) => privateMsg(text, { platform: 'wechat', senderName: '路人甲', senderId: 'u999' });
  const renamed = await bot.decide(stranger('叫我 Master'));
  assert.notEqual(renamed.action, 'command');
  const spell = await bot.decide(stranger('test-spell'));
  assert.equal(spell.action, 'reply', '非主人魔咒按普通对话处理');
  assert.equal(spell.commandType, undefined);
  cleanup();
});

test('同名群友单独 @ 时只恢复自己的上一条问题', async () => {
  const { bot, cleanup } = makeBot();
  await bot.decide(groupMsg('甲的问题是什么', { senderName: '同名', senderId: 'u-a' }));
  await bot.decide(groupMsg('乙的问题是什么', { senderName: '同名', senderId: 'u-b' }));
  const recovered = await bot.decide(groupMsg('@鲸鲸', { atMe: true, senderName: '同名', senderId: 'u-a' }));
  assert.equal(recovered.msg.cleanText, '甲的问题是什么');
  cleanup();
});
