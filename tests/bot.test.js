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

test('短句复述保留当前人设，不因相似度再次请求模型或替换正文', async t => {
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
  assert.equal(result.reply, '山风吹过旧城');
  assert.equal(systems.length, 1);
  assert.ok(systems[0].includes(config.persona.customPrompt));
});

test('正文、气泡和记忆一致，保留普通词语、标点、代码、道歉和行内表情', async t => {
  const { bot, store, cleanup } = makeBot();
  t.after(cleanup);
  bot.config.persona.masterRoast = true;
  bot.config.persona.emojiLevel = '正常';
  bot.config.chat.emojiChance = 1;
  bot.config.chat.privateMaxChars = 120;
  bot.rng = () => 0;
  for (const text of ['3~5！a  !=  b。', '我操作时，我超过了限额。', '需要我帮你吗？米饭刚好。', '你妈妈遇到冒充客服的人。', '对不起，刚才我算错了。', '…', '好👩🏽‍💻呀！', '🐋']) {
    const msg = privateMsg('你到底哪里搞错了', { isMaster: true, senderId: 'wxid_test_master', chatId: 'reply-' + text });
    const decision = { action: 'reply', key: bot.sessionKey(msg), msg };
    store.ensureSession(decision.key);
    const result = await bot.finishReply(decision, text);
    assert.equal(result.text, text);
    assert.deepEqual(result.bubbles, [text]);
    assert.equal(store.messages(decision.key, 1)[0].text, text);
  }
});

test('关闭表情不留碎片，保留链接和缩进，整轮截断不切断组合表情', async t => {
  const { bot, store, cleanup } = makeBot();
  t.after(cleanup);
  const msg = privateMsg('看看');
  const key = bot.sessionKey(msg);
  store.ensureSession(key);
  const finish = text => bot.finishReply({ action: 'reply', key, msg }, text);
  bot.config.chat.emojiChance = 0;
  bot.config.chat.privateMaxChars = 120;
  const a = await finish('网址 https://qwq.test/a?b=1👩🏽‍💻🇨🇳1️⃣\n    a != b');
  assert.equal(a.text, '网址 https://qwq.test/a?b=1\n    a != b');
  assert.equal(a.bubbles.join('\n'), a.text);
  const count = store.messages(key, 20).length;
  assert.deepEqual((await finish('🐋')).bubbles, []);
  assert.equal(store.messages(key, 20).length, count);
  bot.config.persona.emojiLevel = '正常';
  bot.config.chat.emojiChance = 1;
  bot.config.chat.privateMaxChars = 20;
  const b = await finish('字'.repeat(18) + '👩🏽‍💻继续');
  assert.equal(b.text, '字'.repeat(18) + '…');
  assert.deepEqual(b.bubbles, [b.text]);
  assert.equal(store.messages(key, 1)[0].text, b.text);
});

test('分开发送保留句尾符号、链接和剩余正文，表情用量只给本轮提示', async t => {
  const { bot, cleanup } = makeBot();
  t.after(cleanup);
  bot.config.env.autoDetect = false;
  bot.config.websearch.enabled = false;
  bot.config.chat.maxBubbles = 2;
  bot.config.persona.emojiLevel = '正常';
  bot.config.chat.emojiChance = 0.4;
  bot.rng = () => 0.9;
  const decision = await bot.decide(privateMsg('分开发送'));
  assert.match(promptOf(decision), /本轮不使用颜文字或 emoji/);
  assert.equal(decision.msg.separateRequested, true);
  const reply = await bot.finishReply(decision, '第一条！https://example.test/a?x=1。最后。');
  assert.deepEqual(reply.bubbles, ['第一条！', 'https://example.test/a?x=1。最后。']);
  assert.equal(decision.separateText, true);
  bot.rng = () => 0.1;
  const next = await bot.decide(privateMsg('再来一次'));
  assert.doesNotMatch(promptOf(next), /本轮不使用颜文字或 emoji/);
});

test('私聊只去掉开头的明确称呼，正文、引号、名称前缀和缩进保留', t => {
  const { bot, cleanup } = makeBot();
  t.after(cleanup);
  for (const [raw, body] of [
    ['鲸鲸，我想知道鲸鲸的英文名', '我想知道鲸鲸的英文名'],
    ['请拼写鲸鲸的拼音', '请拼写鲸鲸的拼音'],
    ['我看见小鲸在海里游', '我看见小鲸在海里游'],
    ['小鲸鱼有多少种', '小鲸鱼有多少种'],
    ['鲸鲸是谁？', '鲸鲸是谁？'],
    ['@鲸鲸\u2005“鲸鲸”和@鲸鲸 是同一个名字吗', '“鲸鲸”和@鲸鲸 是同一个名字吗'],
    ['小鲸，鲸鲸：\n    对齐', '鲸鲸：\n    对齐'],
  ]) assert.equal(bot.prepareIncoming(privateMsg(raw)).clean.text, body, raw);
});

test('单独点名、曾写死的外号和省略号走当前人设，点名本身进入上下文', async t => {
  const { bot, config, store, cleanup } = makeBot();
  t.after(cleanup);
  config.persona.name = '乐乐';
  config.persona.customPrompt = '天文台值班员。';
  config.env.autoDetect = false;
  config.websearch.enabled = false;
  const inputs = [];
  bot.llm.isMock = false;
  bot.llm.complete = async input => {
    if (input.purpose !== 'chat') return '{"need":false}';
    inputs.push(input);
    return '观测室有人值班';
  };
  for (const [index, raw] of [privateMsg('乐乐'), privateMsg('鲸鲸'), privateMsg('……'),
    groupMsg('@乐乐', { atMe: true }), groupMsg('@鲸鲸', { atMe: true })].entries()) {
    const msg = { ...raw, chatId: 'mention-' + index };
    const result = await bot.handle(msg);
    assert.equal(inputs.length, index + 1, msg.text);
    assert.ok(inputs.at(-1).system.includes(config.persona.customPrompt));
    assert.ok(inputs.at(-1).turns.at(-1).content.includes(msg.text));
    assert.equal(result.reply, '观测室有人值班');
    assert.equal(store.messages(bot.sessionKey(msg), 5)[0].text, msg.text);
  }
});

test('讨论、引用和否定不会触发退场或查号，明确命令仍按权限处理', async t => {
  const { bot, config, store, cleanup } = makeBot();
  t.after(cleanup);
  config.env.autoDetect = false;
  config.websearch.enabled = false;
  const toGroup = text => groupMsg(text, { atMe: true });
  for (const text of ['请帮我解释一下“没问你”是什么意思？', '这句话是让她闭嘴的意思吗？',
    '他说你先去忙，我怎么回？', '不要叫她闭嘴', '「让鲸鲸滚」怎么翻译', '我的微信号是什么的英文怎么写？']) {
    const decision = await bot.decide(toGroup(text));
    assert.equal(decision.action, 'reply', text);
    assert.ok(decision.system, text);
    assert.ok(!store.getState(decision.key).silentUntil);
    bot.releaseReply(decision);
  }
  const quote = await bot.decide(toGroup('“我的微信号是什么？”这句话怎么翻译'));
  assert.ok(quote.system);
  bot.releaseReply(quote);
  const owner = { platform: 'wechat', senderId: 'wxid_test_master' };
  const self = await bot.decide(privateMsg('我的微信号是多少？', owner));
  assert.equal(self.reason, 'self_wxid');
  assert.ok(self.canned.includes(owner.senderId));
  const inGroup = await bot.decide(groupMsg('@鲸鲸 我的微信号是多少？', { ...owner, atMe: true }));
  assert.equal(inGroup.reason, 'self_wxid');
  assert.ok(!inGroup.canned.includes(owner.senderId));
  const denied = await bot.decide(privateMsg('我的微信号是多少？'));
  assert.equal(denied.reason, 'self_wxid');
  assert.ok(!denied.canned.includes(owner.senderId));
  for (const text of ['闭嘴', '让她滚', '没你事儿了，走吧', '请安静一点', '你先去忙吧']) {
    const msg = { ...toGroup(text), chatId: 'dismiss-' + text };
    assert.equal((await bot.decide(msg)).reason, 'dismissed', text);
    assert.equal((await bot.decide({ ...msg, text: '在吗' })).reason, 'silent');
  }
});

test('群里单独点名不重新执行之前的退场或查号指令', async t => {
  const { bot, store, cleanup } = makeBot();
  t.after(cleanup);
  bot.config.env.autoDetect = false;
  bot.config.websearch.enabled = false;
  for (const text of ['闭嘴', '我的微信号是多少', '十点提醒我开会']) {
    const msg = groupMsg('@鲸鲸', { atMe: true, chatId: 'recycled-' + text });
    const key = bot.sessionKey(msg);
    store.ensureSession(key);
    store.appendMessage(key, { role: 'user', name: msg.senderName, uid: msg.senderId, text, ts: Date.now() });
    const decision = await bot.decide(msg);
    assert.equal(decision.msg.cleanText, msg.text);
    assert.equal(promptOf(decision).split(text).length, 2);
    assert.ok(decision.system);
    assert.ok(!store.getState(key).silentUntil);
  }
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

  for (const [command, name] of [['主动', '主动延伸话题'], ['观点', '主动表达观点'], ['顶嘴', '主动顶嘴']]) {
    const changed = await bot.decide(master(command + ' 关'));
    assert.equal(changed.text, '已关闭' + name + '。');
  }

  await bot.decide(master('字数 私聊 4000'));
  await bot.decide(master('长度 群聊 3500'));
  assert.equal(config.chat.privateMaxChars, 4000);
  assert.equal(config.chat.groupMaxChars, 3500);
  await bot.decide(master('回复 长一点'));
  assert.equal(config.chat.privateMaxChars, 4000);
  assert.equal(config.chat.groupMaxChars, 4000);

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

test('同名群友单独 @ 保留当前消息，旧问题按发言人区分', async t => {
  const { bot, cleanup } = makeBot();
  t.after(cleanup);
  await bot.decide(groupMsg('甲的问题是什么', { senderName: '同名', senderId: 'u-a' }));
  await bot.decide(groupMsg('乙的问题是什么', { senderName: '同名', senderId: 'u-b' }));
  const recovered = await bot.decide(groupMsg('@鲸鲸', { atMe: true, senderName: '同名', senderId: 'u-a' }));
  const rows = recovered.turns.at(-1).content.split('\n')
    .filter(line => line.startsWith('{"发言人"')).map(line => JSON.parse(line));
  assert.deepEqual(rows.map(row => row.内容), ['甲的问题是什么', '乙的问题是什么', '@鲸鲸']);
  assert.equal(rows[0].发言人, rows[2].发言人);
  assert.notEqual(rows[0].发言人, rows[1].发言人);
});

test('群聊多段回复触及 90 字时，气泡、回包和最近动态都保留省略号', async t => {
  const { recentMessages } = require('../src/services/status');
  const intro = '甲'.repeat(22);
  const body = '乙'.repeat(65);
  const reply = intro + '\n\n' + body + '完整的后文';
  const config = makeConfig({ chat: { groupMaxChars: 90, maxBubbles: 2, emojiChance: 1 } });
  const { bot, store, cleanup } = makeBot({ config, llm: { isMock: false, model: 'fixture', complete: async () => reply } });
  t.after(cleanup);
  bot.rng = () => 0.99;
  const result = await bot.handle(groupMsg('请逐段翻译', { atMe: true }));
  assert.equal(result.reply, intro + '\n\n' + body + '…');
  assert.deepEqual(result.bubbles, [intro, body + '…']);
  assert.equal(recentMessages(store).find(m => m.role === 'assistant').text, result.reply);
});

test('整轮上限按字符计数，长回复分段后保留尾行，达到上限无需再截断', t => {
  const config = makeConfig({ chat: { privateMaxChars: 4000, maxBubbles: 2 } });
  const { bot, store, cleanup } = makeBot({ config });
  t.after(cleanup);
  bot.rng = () => 0.99;
  const tail = '𠮷'.repeat(3991) + '\n\n末行';
  const text = '开头部分\n' + tail;
  assert.equal(Array.from(text).length, 4000);
  const decision = { action: 'reply', key: 'web:long', msg: privateMsg('给我正文') };
  store.ensureSession(decision.key);
  assert.deepEqual(bot.finalize(decision, text), ['开头部分', tail]);
  assert.equal(store.messages(decision.key, 1)[0].text, text);
  const preview = require('../src/services/status').recentMessages(store)[0].text;
  assert.equal(preview, '开头部分\n' + '𠮷'.repeat(194) + '…');
  const chat = store.chatStore.chats.get(decision.key);
  store.chatStore.replaceMessages(chat, [...chat.messages]);
  assert.equal(store.messages(decision.key, 1)[0].text, text);
  assert.equal(decision.finalText, text);
  assert.deepEqual(bot.finalize({ ...decision, key: 'web:over' }, text + '续'), ['开头部分', tail.slice(0, -1) + '…']);
});

test('单行和明确分条都保留截断标记，避免拆开组合字符', t => {
  const config = makeConfig({ chat: { privateMaxChars: 40, maxBubbles: 2 } });
  const { bot, store, cleanup } = makeBot({ config });
  t.after(cleanup);
  bot.rng = () => 0.99;
  for (const separateRequested of [false, true]) {
    const decision = { action: 'reply', key: 'web:parts', msg: privateMsg('解释一下', { separateRequested }) };
    const prefix = '开头，' + '答'.repeat(35);
    const bubbles = bot.finalize(decision, prefix + 'e\u0301更多内容');
    assert.equal(bubbles.at(-1), (separateRequested ? '答'.repeat(35) : prefix) + '…');
    assert.equal(store.messages(decision.key, 1)[0].text, prefix + '…');
  }
});
