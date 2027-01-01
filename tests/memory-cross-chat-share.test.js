'use strict';

/**
 * 记忆跨会话共享回归：默认隔离、双方白名单、类别限制、隐私过滤和设置热更新。
 * 这一组守的是隐私边界：没有显式开启并同时列出双方会话时，任何共享内容都不能出现。
 */
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const { Store } = require('../src/memory/store');
const share = require('../src/memory/share');
const recordStore = require('../src/memory/recordStore');
const social = require('../src/memory/social');
const { buildMemoryBlock, MEMORY_SCOPE_NOTICE, MEMORY_SHARED_NOTICE } = require('../src/memory/format');
const personCard = require('../src/memory/personCard');
const { DEFAULT_CONFIG, loadConfig } = require('../src/infra/config');
const { checkValue, FIELDS } = require('../src/infra/configSchema');
const { applyConfigPatch } = require('../src/infra/configPatch');
const exampleConfig = require('../config/config.example.json');
const settingsSchema = require('../launcher_flutter/assets/config/windows-settings.json');

// 隐私扫描会把像样的号码当成真手机号：这里拼出来，仓库里不留字面量。
const FAKE_PHONE = ['138', '0013', '8000'].join('');
const PRIVATE_KEY = 'wechat:u:wxid_mom_fixture';
const GROUP_KEY = 'wechat:g:cat_group_fixture';
const OTHER_GROUP = 'wechat:g:other_group_fixture';

function tempStore() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-share-'));
  const store = new Store({ file: path.join(root, 'data', 'store.json'), logger: null });
  return { root, store };
}

function cleanup(root, store) {
  try { store.close(); } finally {
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 8, retryDelay: 60 });
  }
}

function ensureChat(store, key, chatType, title = '') {
  store.ensureSession(key, { platform: 'wechat', chatType, title });
}

function send(store, key, uid, name, text, extra = {}) {
  store.appendMessage(key, {
    role: 'user', uid, name, text, ts: extra.ts || Date.now(), ...extra,
  });
}

function sharedPolicy(over = {}) {
  return {
    ...DEFAULT_CONFIG,
    memory: {
      ...DEFAULT_CONFIG.memory,
      crossChatShare: true,
      shareChats: [GROUP_KEY, PRIVATE_KEY],
      shareKinds: ['social'],
      ...over,
    },
  };
}

test('默认关闭、类别默认仅称呼，启动器字段与配置模板一致且能校验非法值', () => {
  assert.equal(DEFAULT_CONFIG.memory.crossChatShare, false);
  assert.deepEqual(DEFAULT_CONFIG.memory.shareChats, []);
  assert.deepEqual(DEFAULT_CONFIG.memory.shareKinds, ['social']);
  assert.equal(exampleConfig.memory.crossChatShare, false);
  assert.deepEqual(exampleConfig.memory.shareKinds, ['social']);

  const fields = settingsSchema.groups.flatMap((group) => group.fields);
  const byPath = new Map(fields.map((field) => [field.path, field]));
  const toggle = byPath.get('memory.crossChatShare');
  assert.ok(toggle, '启动器必须能编辑共享总开关');
  assert.equal(toggle.kind, 'bool');
  assert.equal(toggle.interface.kind, 'config-patch');
  assert.equal(toggle.interface.readPath, 'config.memory.crossChatShare');
  const chats = byPath.get('memory.shareChats');
  assert.ok(chats, '启动器必须能编辑会话白名单');
  assert.equal(chats.kind, 'multiline');
  assert.equal(chats.interface.requestPath, 'patch.memory.shareChats');
  const kinds = byPath.get('memory.shareKinds');
  assert.ok(kinds, '启动器必须能选择共享类别');
  assert.equal(kinds.kind, 'multiselect');
  assert.deepEqual(kinds.options.map((option) => option.value), ['social', 'fact', 'event']);

  assert.equal(checkValue(true, FIELDS['memory.crossChatShare']), null);
  assert.equal(checkValue([GROUP_KEY, PRIVATE_KEY], FIELDS['memory.shareChats']), null);
  assert.equal(checkValue([], FIELDS['memory.shareChats']), null);
  assert.match(checkValue([GROUP_KEY, GROUP_KEY], FIELDS['memory.shareChats']), /不重复/);
  assert.match(checkValue([GROUP_KEY + ' 带空格'], FIELDS['memory.shareChats']), /空白/);
  assert.equal(checkValue(['social', 'event'], FIELDS['memory.shareKinds']), null);
  assert.match(checkValue(['social', 'private'], FIELDS['memory.shareKinds']), /social/);
});

test('群内同一称呼重复到阈值才写 social；不对旁听或第三人称转述猜归属', () => {
  const { root, store } = tempStore();
  try {
    ensureChat(store, GROUP_KEY, 'group', '猫猫交流群');
    send(store, GROUP_KEY, 'u-coc', 'coc彷徨', '大佬在吗', { addressedToBot: true, ts: 1000 });
    send(store, GROUP_KEY, 'u-coc', 'coc彷徨', '大佬带带我', { addressedToBot: true, ts: 2000 });
    let records = store.chatStore.recordsOf(store.chatStore.chats.get(GROUP_KEY));
    assert.equal(records.filter((item) => item.meta && item.meta.tag === 'social').length, 0, '两次还不够阈值');
    send(store, GROUP_KEY, 'u-coc', 'coc彷徨', '大佬你好', { addressedToBot: true, ts: 3000 });
    records = store.chatStore.recordsOf(store.chatStore.chats.get(GROUP_KEY));
    const socials = records.filter((item) => item.meta && item.meta.tag === 'social');
    assert.equal(socials.length, 1);
    assert.equal(socials[0].subject, 'u-coc');
    assert.equal(socials[0].text, 'coc彷徨 常喊鲸鲸「大佬」');

    const askKey = 'wechat:g:ask_group_fixture';
    ensureChat(store, askKey, 'group', '另一个群');
    for (let i = 0; i < 3; i += 1) send(store, askKey, 'u-ask', '阿海', '以后叫我大佬', { ts: 4000 + i });
    const askSocials = store.chatStore.recordsOf(store.chatStore.chats.get(askKey))
      .filter((item) => item.meta && item.meta.tag === 'social');
    assert.equal(askSocials.length, 1);
    assert.equal(askSocials[0].text, '阿海 要鲸鲸喊「大佬」');

    assert.equal(social.detectSocial('大佬在吗', { addressedToBot: false }), null, '没有点名时不能认定在喊鲸鲸');
    assert.equal(social.detectSocial('他叫我大佬', {}), null, '第三人称转述不能记到说话人头上');
  } finally {
    cleanup(root, store);
  }
});

test('默认隔离；开启后只有白名单双方可按类别互读，关闭或移出名单立即恢复', () => {
  const { root, store } = tempStore();
  try {
    ensureChat(store, GROUP_KEY, 'group', '猫猫交流群');
    ensureChat(store, PRIVATE_KEY, 'private', '妈妈');
    ensureChat(store, OTHER_GROUP, 'group', '不在白名单的群');
    for (let i = 0; i < 3; i += 1) {
      send(store, GROUP_KEY, 'u-coc', 'coc彷徨', '大佬在吗', { addressedToBot: true, ts: 1000 + i });
    }

    const ask = () => store.buildContext({ key: PRIVATE_KEY, uid: 'u-mom', name: '妈妈', query: '群里谁喊你大佬' });
    const off = ask();
    assert.equal(off.shared.length, 0);
    assert.ok(!off.block.includes('大佬'), '默认关闭时共享称呼不能进入私聊：' + off.block);

    store.replan(sharedPolicy());
    const on = ask();
    assert.equal(on.shared.length, 1);
    assert.match(on.block, /coc彷徨 常喊鲸鲸「大佬」/);
    assert.match(on.block, /【白名单会话共享】/);
    assert.match(on.block, /标了「共享」/);
    assert.doesNotMatch(on.block, /这些只来自当前这个聊天/);
    assert.equal(on.memoryNotice, MEMORY_SHARED_NOTICE);

    const outsider = store.buildContext({ key: OTHER_GROUP, uid: 'u-x', name: '路人', query: '大佬' });
    assert.equal(outsider.shared.length, 0, '当前会话不在白名单不能读取');
    assert.ok(!outsider.block.includes('coc彷徨'));

    store.replan(sharedPolicy({ shareChats: [GROUP_KEY] }));
    assert.equal(ask().shared.length, 0, '来源会话不在白名单不能读取');
    store.replan(sharedPolicy({ shareChats: [PRIVATE_KEY] }));
    assert.equal(ask().shared.length, 0, '当前会话不在白名单不能读取');
    store.replan(sharedPolicy({ shareKinds: ['fact'] }));
    assert.equal(ask().shared.length, 0, '未勾选 social 时不能读取称呼');
    store.replan(sharedPolicy({ crossChatShare: false }));
    const closed = ask();
    assert.equal(closed.shared.length, 0, '关闭总开关立即恢复隔离');
    assert.ok(!closed.block.includes('大佬'));
  } finally {
    cleanup(root, store);
  }
});

test('隐私类别、地址、过敏和号码即使勾选 fact 也不会跨会话', () => {
  const { root, store } = tempStore();
  try {
    ensureChat(store, GROUP_KEY, 'group', '猫猫交流群');
    ensureChat(store, PRIVATE_KEY, 'private', '妈妈');
    for (let i = 0; i < 3; i += 1) {
      send(store, GROUP_KEY, 'u-coc', 'coc彷徨', '大佬在吗', { addressedToBot: true, ts: 1000 + i });
    }
    store.addNote(GROUP_KEY, 'u-coc', { text: '我住在西湖区文三路 128 号', kind: 'fact' });
    store.addNote(GROUP_KEY, 'u-coc', { text: '我对花生过敏', kind: 'taboo' });
    store.addNote(GROUP_KEY, 'u-coc', { text: `电话 ${FAKE_PHONE}`, kind: 'fact' });
    store.addNote(GROUP_KEY, 'u-coc', { text: '喜欢猫', kind: 'fact' });
    store.replan(sharedPolicy({ shareKinds: ['social', 'fact', 'event'] }));

    const ctx = store.buildContext({ key: PRIVATE_KEY, uid: 'u-mom', name: '妈妈', query: '西湖区 文三路 花生 过敏 电话 猫' });
    assert.match(ctx.block, /coc彷徨 常喊鲸鲸「大佬」/);
    assert.match(ctx.block, /coc彷徨：喜欢猫/);
    assert.ok(!ctx.block.includes('西湖区'));
    assert.ok(!ctx.block.includes('文三路'));
    assert.ok(!ctx.block.includes('花生'));
    assert.ok(!ctx.block.includes(FAKE_PHONE));
  } finally {
    cleanup(root, store);
  }
});

test('共享配置经 /api/config 同一写入路径保存后热更新到 Store，非法类别整批拒绝', () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-share-api-'));
  const configFile = path.join(root, 'config.json');
  fs.writeFileSync(configFile, '{}');
  const config = loadConfig({ root, env: {} });
  const store = new Store({ file: path.join(root, 'data', 'store.json'), limits: { ...config.memory }, logger: null });
  const runtime = { config, store, logger: { info() {}, warn() {}, error() {} } };
  try {
    ensureChat(store, GROUP_KEY, 'group', '猫猫交流群');
    ensureChat(store, PRIVATE_KEY, 'private', '妈妈');
    for (let i = 0; i < 3; i += 1) {
      send(store, GROUP_KEY, 'u-coc', 'coc彷徨', '大佬在吗', { addressedToBot: true, ts: 1000 + i });
    }
    const ask = () => store.buildContext({ key: PRIVATE_KEY, uid: 'u-mom', name: '妈妈', query: '群里谁喊你大佬' });
    assert.equal(ask().shared.length, 0);

    applyConfigPatch(runtime, {
      'memory.crossChatShare': true,
      'memory.shareChats': [GROUP_KEY, PRIVATE_KEY],
      'memory.shareKinds': ['social'],
    });
    assert.equal(config.memory.crossChatShare, true);
    const saved = JSON.parse(fs.readFileSync(configFile, 'utf8'));
    assert.equal(saved.memory.crossChatShare, true);
    assert.deepEqual(saved.memory.shareChats, [GROUP_KEY, PRIVATE_KEY]);
    assert.match(ask().block, /coc彷徨 常喊鲸鲸「大佬」/);

    assert.throws(() => applyConfigPatch(runtime, { 'memory.shareKinds': ['social', 'private'] }), /shareKinds|类别/);
    assert.deepEqual(config.memory.shareKinds, ['social'], '非法值不能改动已生效配置');
    assert.deepEqual(JSON.parse(fs.readFileSync(configFile, 'utf8')).memory.shareKinds, ['social']);
  } finally {
    cleanup(root, store);
  }
});

test('记忆块只在真正放入共享行时使用共享声明；无共享行保持原隔离声明', () => {
  const card = personCard.newCard({ chatId: PRIVATE_KEY, uid: 'u-mom', name: '妈妈' });
  card.preferences.push({ text: '喜欢猫', confidence: 0.9, createdAt: 1, lastMentionedAt: 1 });
  const local = buildMemoryBlock({ card, budget: 500 });
  assert.ok(local.includes(MEMORY_SCOPE_NOTICE));
  assert.ok(!local.includes(MEMORY_SHARED_NOTICE));
  const shared = buildMemoryBlock({ card, shared: ['[共享] 阿海 常喊鲸鲸「大佬」'], budget: 500 });
  assert.ok(shared.includes('[共享] 阿海 常喊鲸鲸「大佬」'));
  assert.ok(shared.includes(MEMORY_SHARED_NOTICE));
  assert.ok(!shared.includes(MEMORY_SCOPE_NOTICE));

  const policy = share.normalizeSharePolicy({ crossChatShare: false, shareChats: [GROUP_KEY], shareKinds: ['social'] });
  assert.equal(policy.enabled, false);
  assert.ok(policy.chats.has(GROUP_KEY));
  assert.ok(policy.kinds.has('social'));
});

test('旧记录缺失/空/空白 meta.tag 不共享；显式 fact 共享；移出白名单后同进程与重启都不复用', () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-share-tag-'));
  const file = path.join(root, 'data', 'store.json');
  let store = new Store({ file, logger: null });
  const ask = () => store.buildContext({ key: PRIVATE_KEY, uid: 'u-mom', name: '妈妈', query: '猫 狗 鸟 鱼' });
  try {
    ensureChat(store, GROUP_KEY, 'group', '猫猫交流群');
    ensureChat(store, PRIVATE_KEY, 'private', '妈妈');
    store.addNote(GROUP_KEY, 'u-coc', { text: '喜欢猫', kind: 'fact' });
    store.addNote(GROUP_KEY, 'u-coc', { text: '喜欢狗', kind: 'fact' });
    store.addNote(GROUP_KEY, 'u-coc', { text: '喜欢鸟', kind: 'fact' });
    store.addNote(GROUP_KEY, 'u-coc', { text: '喜欢鱼', kind: 'fact' });
    // 模拟旧版落盘记录：写入时没有分类依据，读取侧不能替它猜成 fact。
    const records = store.chatStore.recordsOf(store.chatStore.chats.get(GROUP_KEY));
    const byText = new Map(records.map((item) => [item.text, item]));
    assert.equal(byText.get('喜欢猫').meta.tag, 'fact', '新写入必须落显式 meta.tag');
    delete byText.get('喜欢狗').meta.tag;
    byText.get('喜欢鸟').meta.tag = '';
    byText.get('喜欢鱼').meta.tag = '   ';
    recordStore.writeSubjects(store.memoryDir, 'u-coc', records);
    store.chatStore.markRecordsDirty(store.chatStore.chats.get(GROUP_KEY));

    store.replan(sharedPolicy({ shareKinds: ['social', 'fact'] }));
    const on = ask();
    assert.equal(on.shared.length, 1, '只有显式 fact 能共享');
    assert.match(on.block, /喜欢猫/);
    for (const text of ['喜欢狗', '喜欢鸟', '喜欢鱼']) assert.ok(!on.block.includes(text), text);

    // 同进程移出白名单：下一轮立即隔离，不复用上一轮拼好的共享块。
    store.replan(sharedPolicy({ shareChats: [PRIVATE_KEY], shareKinds: ['social', 'fact'] }));
    const removed = ask();
    assert.equal(removed.shared.length, 0);
    assert.ok(!removed.block.includes('喜欢猫'));

    // 重启后旧记录仍不共享、显式 fact 仍共享；再次移出白名单仍隔离。
    store.close();
    store = new Store({ file, logger: null });
    store.replan(sharedPolicy({ shareKinds: ['social', 'fact'] }));
    const restarted = ask();
    assert.equal(restarted.shared.length, 1, '重启后仍只有显式 fact 能共享');
    assert.match(restarted.block, /喜欢猫/);
    for (const text of ['喜欢狗', '喜欢鸟', '喜欢鱼']) assert.ok(!restarted.block.includes(text), text);
    store.replan(sharedPolicy({ shareChats: [PRIVATE_KEY], shareKinds: ['social', 'fact'] }));
    const removedAfterRestart = ask();
    assert.equal(removedAfterRestart.shared.length, 0);
    assert.ok(!removedAfterRestart.block.includes('喜欢猫'));
  } finally {
    cleanup(root, store);
  }
});

test('显式开启事实共享仍排除联系方式、诊断和金额，普通偏好继续可见', () => {
  const { root, store } = tempStore();
  try {
    ensureChat(store, GROUP_KEY, 'group');
    ensureChat(store, PRIVATE_KEY, 'private');
    const exampleEmail = ['fixture', 'example.invalid'].join('@');
    const privateFacts = ['联系邮箱 ' + exampleEmail, '诊断为糖尿病', '账户余额 1234 元'];
    for (const text of [...privateFacts, '喜欢青苹果']) {
      store.addNote(GROUP_KEY, 'u-a', { text, kind: 'fact' }, { name: '小甲' });
    }
    store.replan(sharedPolicy({ shareKinds: ['fact'] }));
    const ctx = store.buildContext({ key: PRIVATE_KEY, uid: 'u-b', query: '邮箱 糖尿病 账户余额 青苹果' });
    assert.match(ctx.block, /喜欢青苹果/);
    assert.deepEqual(privateFacts.map((text) => ctx.block.includes(text)), [false, false, false]);
    assert.equal(ctx.shared.length, 1);
    for (const text of [exampleEmail.replace('@', '＠'), '报销￥１２３４', '转账三百元', '诊\u200b断报告',
      FAKE_PHONE.slice(0, 3) + '-' + FAKE_PHONE.slice(3), '血压偏高', '收货地址在花园路']) {
      assert.equal(share.isSensitiveText(text), true);
    }
  } finally {
    cleanup(root, store);
  }
});

test('事件按本人来源和分类判断，隐私标签、敏感摘要、多人归属不清均不共享', () => {
  const policy = share.normalizeSharePolicy(sharedPolicy({ shareKinds: ['event'] }).memory);
  const event = { kind: 'event', state: 'active', subject: 'u-a', text: '参加读书会',
    meta: { participants: ['u-a'], title: '读书会', summary: '本周聊散文' } };
  assert.equal(share.shareable(event, policy), 'event');
  for (const change of [{ tag: 'private' }, { tag: 'taboo' }, { tag: 'other' }, { sensitive: true },
    { summary: '有一份诊断报告' }, { participants: ['u-b'] }, { participants: ['u-a', 'u-b'] }]) {
    assert.equal(share.shareable({ ...event, meta: { ...event.meta, ...change } }, policy), '');
  }
});

test('白名单检查记录的原始会话和成员，不借用缓存、缺失来源或同名身份', () => {
  const { root, store } = tempStore();
  try {
    ensureChat(store, GROUP_KEY, 'group');
    ensureChat(store, PRIVATE_KEY, 'private');
    store.addNote(GROUP_KEY, 'u-a', { text: '喜欢青苹果', kind: 'fact' }, { name: '同名' });
    store.replan(sharedPolicy({ shareKinds: ['fact'] }));
    const chat = store.chatStore.chats.get(GROUP_KEY);
    const [record] = store.chatStore.recordsOf(chat);
    const ask = () => store.buildContext({ key: PRIVATE_KEY, uid: 'u-b', query: '青苹果' }).shared;
    assert.equal(ask().length, 1);
    const source = record.source;
    for (const bad of [undefined, {}, { ...source, chatId: OTHER_GROUP }]) {
      record.source = bad;
      assert.equal(ask().length, 0);
    }
    record.source = source;
    record.subject = 'u-unknown';
    assert.equal(ask().length, 0);
    record.subject = 'u-a';
    const member = chat.people.get('u-a');
    member.chatId = OTHER_GROUP;
    assert.equal(ask().length, 0);
    member.chatId = GROUP_KEY;
    member.uid = 'u-b';
    assert.equal(ask().length, 0);
    member.uid = 'u-a';
    store.replan(sharedPolicy({ shareChats: [GROUP_KEY, ' ' + PRIVATE_KEY], shareKinds: ['fact'] }));
    assert.equal(ask().length, 0);
    store.replan(sharedPolicy({ shareKinds: [['fact']] }));
    assert.equal(ask().length, 0);
    store.replan(sharedPolicy({ shareKinds: ['fact'] }));
    assert.equal(ask().length, 1);
    store.replan({});
    assert.equal(ask().length, 0);
  } finally {
    cleanup(root, store);
  }
});

test('未知主体和借用已授权接收方前缀的超长会话不能跨会话读取', () => {
  const { root, store } = tempStore();
  try {
    const receiver = PRIVATE_KEY.padEnd(240, 'x');
    ensureChat(store, GROUP_KEY, 'group');
    ensureChat(store, receiver, 'private');
    for (const uid of ['unknown', 'anonymous', 'u-a']) {
      store.addNote(GROUP_KEY, uid, { text: '喜欢青苹果' + uid, kind: 'fact' });
    }
    store.replan(sharedPolicy({ shareChats: [GROUP_KEY, receiver], shareKinds: ['fact'] }));
    const ask = (key) => store.buildContext({ key, uid: 'u-b', query: '青苹果' }).shared;
    assert.equal(ask(receiver + '-other').length, 0);
    assert.equal(ask(receiver).length, 1);
    assert.match(ask(receiver)[0].text, /u-a/);
  } finally {
    cleanup(root, store);
  }
});

test('同名或同一成员出现在两群中，移出接收方后下一轮和重启均不复用', () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-share-revoke-'));
  const file = path.join(root, 'data', 'store.json');
  let store = new Store({ file, logger: null });
  try {
    for (const key of [GROUP_KEY, OTHER_GROUP]) ensureChat(store, key, 'group');
    ensureChat(store, PRIVATE_KEY, 'private');
    store.addNote(GROUP_KEY, 'u-a', { text: '喜欢青苹果', kind: 'fact' }, { name: '同名' });
    store.addNote(OTHER_GROUP, 'u-a', { text: '喜欢红樱桃', kind: 'fact' }, { name: '同名' });
    store.addNote(OTHER_GROUP, 'u-b', { text: '喜欢西瓜', kind: 'fact' }, { name: '同名' });
    const ask = (shareChats) => {
      store.replan(sharedPolicy({ shareChats, shareKinds: ['fact'] }));
      return store.buildContext({ key: PRIVATE_KEY, uid: 'u-read', query: '青苹果 红樱桃 西瓜' }).block;
    };
    const first = ask([GROUP_KEY, PRIVATE_KEY]);
    assert.match(first, /青苹果/);
    assert.doesNotMatch(first, /红樱桃|西瓜/);
    assert.doesNotMatch(ask([GROUP_KEY, OTHER_GROUP]), /青苹果|红樱桃|西瓜/);
    store.close();
    store = new Store({ file, logger: null });
    assert.doesNotMatch(ask([GROUP_KEY, OTHER_GROUP]), /青苹果|红樱桃|西瓜/);
    const second = ask([OTHER_GROUP, PRIVATE_KEY]);
    assert.match(second, /红樱桃/);
    assert.match(second, /西瓜/);
    assert.doesNotMatch(second, /青苹果/);
  } finally {
    cleanup(root, store);
  }
});

test('明确请求和点名称呼区分方向，否定、转述和反问均不生成称呼', () => {
  const detect = (text) => social.detectSocial(text, { addressedToBot: true });
  assert.deepEqual(detect('以后叫我大佬'), { kind: 'ask_call', title: '大佬' });
  assert.deepEqual(detect('请叫我「老师」吧'), { kind: 'ask_call', title: '老师' });
  assert.deepEqual(detect('大佬，你好'), { kind: 'call_bot', title: '大佬' });
  for (const text of ['不要叫我大佬', '别再喊我老师', '他叫我大佬', '他说，叫我老师',
    '你为什么要叫我大佬？', '你是老板吗', '大佬是他', '大佬是谁？', '老板娘早', '叫我大佬才怪']) {
    assert.equal(detect(text), null, text);
  }
});

test('三条不同有效消息才产生称呼，错误、重放和旁人的话不算本人证据', () => {
  const { root, store } = tempStore();
  try {
    ensureChat(store, GROUP_KEY, 'group');
    const chat = store.chatStore.chats.get(GROUP_KEY);
    const messages = () => store.chatStore.recordsOf(chat).filter((r) => r.meta.tag === 'social');
    const say = (msgId, extra = {}) => store.appendMessage(GROUP_KEY, {
      role: 'user', name: '甲', uid: 'u-a', text: '大佬你好', addressedToBot: true, msgId, ...extra,
    });
    say('failed', { error: true });
    const first = say('one');
    say('one');
    say('other', { uid: 'u-b' });
    say('assistant', { role: 'assistant' });
    const second = say('two');
    assert.equal(messages().length, 0);
    const third = say('three');
    assert.equal(messages().length, 1);
    assert.deepEqual(messages()[0].source.messageIds, [first.id, second.id, third.id]);
    assert.equal(messages()[0].source.chatId, GROUP_KEY);
  } finally {
    cleanup(root, store);
  }
});

test('称呼达到阈值后，无关消息或另一个称呼不能再更新旧的命中次数和来源', () => {
  const { root, store } = tempStore();
  try {
    ensureChat(store, GROUP_KEY, 'group');
    const records = () => store.chatStore.recordsOf(store.chatStore.chats.get(GROUP_KEY))
      .filter((r) => r.meta.tag === 'social');
    for (let i = 0; i < 3; i++) send(store, GROUP_KEY, 'u-a', '甲', '以后叫我大佬');
    const [before] = records();
    assert.ok(before);
    send(store, GROUP_KEY, 'u-a', '甲', '明天天气如何');
    send(store, GROUP_KEY, 'u-a', '甲', '以后叫我老师');
    assert.deepEqual(records(), [before]);
  } finally {
    cleanup(root, store);
  }
});

test('匿名群消息不能合并为同一个人的称呼记录', () => {
  const { root, store } = tempStore();
  try {
    ensureChat(store, GROUP_KEY, 'group');
    for (let i = 0; i < 3; i++) send(store, GROUP_KEY, 'unknown', '群友' + i, '以后叫我大佬');
    const records = store.chatStore.recordsOf(store.chatStore.chats.get(GROUP_KEY));
    assert.equal(records.filter((r) => r.meta.tag === 'social').length, 0);
  } finally {
    cleanup(root, store);
  }
});

test('明确回复或提及其他群友的请求不作为给鲸鲸的称呼证据', () => {
  const { root, store } = tempStore();
  try {
    ensureChat(store, GROUP_KEY, 'group');
    const say = (extra) => send(store, GROUP_KEY, 'u-a', '小甲', '以后叫我大佬', extra);
    say({ replyToUserId: 'u-b' });
    say({ replyToName: '小乙' });
    say({ mentionedNames: ['小乙'] });
    say({ inferredTargetNames: ['小乙'] });
    const records = () => store.chatStore.recordsOf(store.chatStore.chats.get(GROUP_KEY))
      .filter((r) => r.meta.tag === 'social');
    say({});
    say({});
    assert.equal(records().length, 0);
    say({});
    assert.equal(records().length, 1);
  } finally {
    cleanup(root, store);
  }
});

test('仅凭 social 标签不能将旧记录或任意正文带到其他会话', () => {
  const { root, store } = tempStore();
  try {
    ensureChat(store, GROUP_KEY, 'group');
    ensureChat(store, PRIVATE_KEY, 'private');
    for (let i = 0; i < 3; i++) send(store, GROUP_KEY, 'u-a', '小甲', '大佬你好', { addressedToBot: true });
    store.replan(sharedPolicy());
    const ask = () => store.buildContext({ key: PRIVATE_KEY, uid: 'u-b', query: '大佬' }).shared;
    assert.equal(ask().length, 1);
    const entry = store.chatStore.recordsOf(store.chatStore.chats.get(GROUP_KEY)).find((r) => r.meta.tag === 'social');
    const ids = entry.source.messageIds;
    entry.source.messageIds = ['one', 'one', 'one'];
    assert.equal(ask().length, 0);
    entry.source.messageIds = ids;
    entry.text = '小甲 常喊鲸鲸「任意内容」';
    assert.equal(ask().length, 0);
  } finally {
    cleanup(root, store);
  }
});

test('个人保密要求不能在抽取短偏好、手动记忆或重启后消失', () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-share-private-'));
  const file = path.join(root, 'data', 'store.json');
  let store = new Store({ file, logger: null });
  try {
    ensureChat(store, GROUP_KEY, 'group');
    ensureChat(store, PRIVATE_KEY, 'private');
    send(store, GROUP_KEY, 'u-a', '小甲', '我喜欢蓝莓，别告诉别人');
    send(store, GROUP_KEY, 'u-a', '小甲', '我喜欢橙子');
    store.manualRemember(GROUP_KEY, 'u-a', '喜欢樱桃，这件事请保密');
    store.addNote(GROUP_KEY, 'u-a', { text: '喜欢西瓜', kind: 'private' });
    store.addNote(GROUP_KEY, 'u-a', { text: '喜欢柠檬', kind: 'fact', sensitive: true });
    const check = () => {
      store.replan(sharedPolicy({ shareKinds: ['fact'] }));
      const source = store.chatStore.recordsOf(store.chatStore.chats.get(GROUP_KEY));
      assert.ok(source.some((r) => r.text === '我喜欢蓝莓'), '保留本会话短偏好');
      const ctx = store.buildContext({ key: PRIVATE_KEY, uid: 'u-b', query: '蓝莓 橙子 樱桃 西瓜 柠檬' });
      assert.match(ctx.block, /橙子/);
      assert.deepEqual(['蓝莓', '樱桃', '西瓜', '柠檬'].map((word) => ctx.block.includes(word)), [false, false, false, false]);
    };
    check();
    store.close();
    store = new Store({ file, logger: null });
    check();
  } finally {
    cleanup(root, store);
  }
});

test('健康事件不跨会话，普通事件保留', () => {
  const { root, store } = tempStore();
  try {
    ensureChat(store, GROUP_KEY, 'group');
    ensureChat(store, PRIVATE_KEY, 'private');
    send(store, GROUP_KEY, 'u-a', '小甲', '我生病了');
    send(store, GROUP_KEY, 'u-a', '小甲', '我毕业了');
    store.replan(sharedPolicy({ shareKinds: ['event'] }));
    const first = store.buildContext({ key: PRIVATE_KEY, uid: 'u-b', query: '生病 毕业' });
    assert.match(first.block, /毕业/);
    assert.doesNotMatch(first.block, /生病/);
  } finally {
    cleanup(root, store);
  }
});

test('跨会话引用须有可核对的本人原文，清理、错引或隐藏后均失效', () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-share-hidden-'));
  const file = path.join(root, 'data', 'store.json');
  let store = new Store({ file, logger: null });
  try {
    ensureChat(store, GROUP_KEY, 'group');
    ensureChat(store, PRIVATE_KEY, 'private');
    send(store, GROUP_KEY, 'u-b', '小乙', '在吗');
    send(store, GROUP_KEY, 'u-a', '小甲', '我喜欢草莓');
    const cfg = sharedPolicy({ shareKinds: ['fact'] });
    store.replan(cfg);
    const ask = () => store.buildContext({ key: PRIVATE_KEY, uid: 'u-b', query: '草莓' }).block;
    assert.match(ask(), /草莓/);
    const chat = store.chatStore.chats.get(GROUP_KEY);
    const record = store.chatStore.recordsOf(chat).find((r) => r.subject === 'u-a');
    const ids = record.source.messageIds;
    for (const id of ['missing', chat.messages[0].id]) {
      record.source.messageIds = [id];
      assert.doesNotMatch(ask(), /草莓/);
    }
    record.source.messageIds = ids;
    assert.match(ask(), /草莓/);
    store.redactLastMessage(GROUP_KEY, '自定义隐藏');
    assert.doesNotMatch(ask(), /草莓/);
    store.close();
    store = new Store({ file, logger: null });
    store.replan(cfg);
    assert.doesNotMatch(ask(), /草莓/);
  } finally {
    cleanup(root, store);
  }
});

test('同一偏好重复合并时，后补的保密要求不能被最早的普通来源覆盖', () => {
  const { root, store } = tempStore();
  try {
    ensureChat(store, GROUP_KEY, 'group');
    ensureChat(store, PRIVATE_KEY, 'private');
    const say = (text) => send(store, GROUP_KEY, 'u-a', '小甲', text);
    const ask = () => store.buildContext({ key: PRIVATE_KEY, uid: 'u-b', query: '蓝莓 橙子' }).block;
    store.replan(sharedPolicy({ shareKinds: ['fact'] }));
    say('我喜欢蓝莓');
    say('我喜欢橙子');
    assert.match(ask(), /蓝莓/);
    say('我喜欢蓝莓，别告诉别人');
    assert.doesNotMatch(ask(), /蓝莓/);
    say('我喜欢蓝莓');
    assert.doesNotMatch(ask(), /蓝莓/);
    assert.match(ask(), /橙子/);
  } finally {
    cleanup(root, store);
  }
});
