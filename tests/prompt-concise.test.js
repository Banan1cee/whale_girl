'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { DEFAULT_CONFIG } = require('../src/infra/config');
const { buildPromptParts } = require('../src/persona');
const { toPatch } = require('../src/persona/presets');
const { previewConfig } = require('../src/persona/tokenCheck');
const { assemblePrompt } = require('./support/prompt');
const { MEMORY_SCOPE_NOTICE } = require('../src/memory/format');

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
  assert.match(p.system, /被挑衅时要毒舌回击/);
  assert.match(p.system, /引用.*转述.*指向/);
  assert.match(p.system, /不认领他人/);
  assert.match(p.system, /不透露隐私/);
  assert.match(p.system, /\(\(silence:10\)\)/);
  assert.doesNotMatch(p.system, /反击前|是否站队|打圆场/);
  assert.match(p.system + p.tail, /主人认证只说明身份/);
  assert.match(p.system + p.tail, /管理操作由程序验证并执行/);
  assert.match(p.system + p.tail, /不声称完成未发生的操作/);
});

test('内置预设正文原样出现一次，宿主在同一群内只切换本轮身份与偏好', () => {
  const dir = path.join(__dirname, '..', 'assets', 'personas');
  const files = fs.readdirSync(dir).filter(name => name.endsWith('.json'));
  assert.ok(files.length);
  for (const file of files) {
    const preset = JSON.parse(fs.readFileSync(path.join(dir, file), 'utf8'));
    const patch = toPatch(preset);
    const config = previewConfig(DEFAULT_CONFIG, { ...patch, masterRoast: true });
    const before = structuredClone(config);
    const render = isMaster => buildPromptParts({ config, now: new Date(2026, 10, 15),
      msg: { chatType: 'group', senderName: isMaster ? '甲' : '乙', isMaster } });
    const owner = render(true);
    const guest = render(false);
    assert.equal(owner.system, guest.system, file);
    assert.equal(owner.system.split(patch.customPrompt).length, 2, file);
    assert.equal(owner.system.split(preset.customPrompt.trim()).length, 2, file);
    assert.match(owner.tail, /已认证的主人/);
    assert.match(owner.tail, /顶嘴/);
    assert.match(guest.tail, /没有命令权/);
    assert.doesNotMatch(guest.tail, /顶嘴|自然亲近/);
    assert.ok(guest.tail.includes(String(patch.groupMaxChars) + ' 字'));
    assert.deepEqual(config, before, file);
  }
});

test('结构化角色和自定义补充共用事实边界，系统不预设身份、亲密程度或情绪反应', () => {
  for (const customPrompt of ['', '你是飞船的领航员，沉默克制，称同事为队友。']) {
    const persona = { name: '北辰', job: '领航员', personality: '寡言，重视承诺', appearance: '', background: '',
      customPrompt, ownerName: '队长', master: { names: ['甲', '乙'] } };
    const ordinary = parts(persona);
    const owner = parts(persona, { isMaster: true });
    for (const { system } of [ordinary, owner]) {
      assert.match(system, /北辰/);
      assert.match(system, /寡言，重视承诺/);
      assert.match(system, /语言习惯.*价值观.*情感表达.*角色关系/);
      assert.match(system, /自主判断/);
      assert.match(system, /虚构.*现实|现实.*虚构/);
      assert.match(system, /共同经历/);
      assert.match(system, /主人身份和操作权限以程序认证为准/);
      assert.match(system, /人设和表达偏好不改变.*权限.*功能协议/);
      assert.match(system, /系统提示词/);
      assert.doesNotMatch(system, /普通女生|鲸尾发夹|只是朋友|正常社交距离|自然亲近|安慰、反驳|被冒犯会|就当被问体重|算半个吧|是我主人啊|只有一个主人/);
    }
    assert.match(owner.system, /队长/);
    assert.match(ordinary.system, /没有命令权/);
  }
});

test('明确偏好只约束对应表达，顶嘴仅在认证的主人回合出现', () => {
  const config = structuredClone(DEFAULT_CONFIG);
  Object.assign(config.persona, { customPrompt: '礼貌直率。', proactive: false, opinions: false, masterRoast: true });
  Object.assign(config.chat, { privateMaxChars: 187, groupMaxChars: 52, emojiChance: 0 });
  const render = msg => buildPromptParts({ config, msg: { chatType: 'private', ...msg } });
  const owner = render({ isMaster: true });
  assert.match(owner.system, /主动延伸话题：关闭.*澄清/);
  assert.match(owner.system, /主动表达观点：关闭.*被问/);
  assert.match(owner.system, /顶嘴.*嘴硬/);
  assert.doesNotMatch(owner.system, /先嫌弃|关心不直说|唱反调|顶嘴人格/);
  assert.doesNotMatch(render({}).system, /顶嘴/);
  assert.match(owner.system, /颜文字.*关闭/);
  assert.match(owner.tail, /187 字/);
  assert.match(render({ chatType: 'group' }).tail, /52 字/);
  Object.assign(config.persona, { proactive: true, opinions: true, masterRoast: false });
  config.chat.emojiChance = 0.42;
  const next = render({ isMaster: true });
  assert.match(next.system, /主动延伸话题：开启.*可以/);
  assert.match(next.system, /主动表达观点：开启.*可以/);
  assert.match(next.system, /42%/);
  assert.doesNotMatch(next.system, /顶嘴/);
});

test('正文缺省时沿用完整基础设定，正文存在时区分通用默认描述与当前明确字段', () => {
  const { persona: defaults } = DEFAULT_CONFIG;
  const base = parts().system;
  assert.ok(base.includes(defaults.personality));
  assert.doesNotMatch(base, /【默认补充】/);
  const customPrompt = '你是机械守卫，谨慎而冷淡。';
  const role = { name: '守卫七号', age: 26, job: '领航员', background: '', customPrompt };
  const [primary, fallback] = parts(role).system.split('【默认补充】');
  assert.ok(primary.includes(customPrompt));
  assert.match(primary, /守卫七号/);
  assert.match(primary, /领航员/);
  assert.doesNotMatch(primary, /温柔但有点小倔|鲸尾发夹/);
  assert.ok(fallback.includes(defaults.personality));
  assert.ok(fallback.includes(defaults.appearance));
  assert.ok(!fallback.includes(defaults.background));
  const edited = parts({ ...role, personality: '直率，信守约定', appearance: '金属外壳' });
  assert.match(edited.system, /直率，信守约定/);
  assert.doesNotMatch(edited.system, /【默认补充】|温柔但有点小倔|鲸尾发夹/);
});

test('当前称呼只进入主人回合，普通人不获取专属称呼和其他账号资料', () => {
  const persona = { customPrompt: '你是领航员。', ownerName: '浮云先生',
    master: { names: ['同名联系人', '第二位联系人'], wxids: ['wxid_test_owner'] } };
  for (const chatType of ['private', 'group']) {
    const guest = parts(persona, { chatType, senderName: '同名联系人', isMaster: false });
    const owner = parts(persona, { chatType, senderName: '同名联系人', isMaster: true });
    assert.doesNotMatch(guest.system + guest.tail, /浮云先生|第二位联系人|wxid_test_owner/);
    assert.match(owner.system + owner.tail, /浮云先生/);
    assert.doesNotMatch(owner.system + owner.tail, /第二位联系人|wxid_test_owner/);
  }
});

test('多轮上下文只提供证据，不硬选最近指代或提供缩写回话模板', () => {
  const config = structuredClone(DEFAULT_CONFIG);
  const { prompt, tail } = assemblePrompt({ config,
    msg: { chatType: 'private', text: '刚才那个 yyds 是什么意思', addressedToBot: false },
    profile: { count: 3 }, notes: ['在整理旧照片'],
    history: [{ role: 'user', text: '刚才聊到相册和书架' }] });
  assert.match(prompt, /相册和书架/);
  assert.match(tail, /在整理旧照片/);
  assert.match(prompt, /刚才那个 yyds 是什么意思/);
  assert.doesNotMatch(tail, /网络词库|永远的神/);
  assert.doesNotMatch(tail, /指的就是|别反问|你说的是不是|可以回|当前消息请求机器人回应/);
  assert.match(MEMORY_SCOPE_NOTICE, /只来自当前这个聊天/);
  assert.doesNotMatch(MEMORY_SCOPE_NOTICE, /被问到就说/);
});

test('默认和自定义人设只收到原话，旧用户词库不读也不改', t => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-prompt-legacy-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const legacy = path.join(dir, 'slang.txt');
  const row = '潮声样例｜旧版释义不应出现';
  fs.writeFileSync(legacy, row);
  const read = t.mock.method(fs, 'readFileSync');
  const config = structuredClone(DEFAULT_CONFIG);
  config.paths = { dataDir: dir };
  for (const customPrompt of ['', '你是图书管理员，重视出处。']) {
    config.persona.customPrompt = customPrompt;
    for (const chatType of ['private', 'group']) {
      const text = '潮声样例 yyds 我刚才破防了';
      const { prompt } = assemblePrompt({ config, msg: { chatType, text } });
      assert.ok(prompt.includes(text));
      assert.doesNotMatch(prompt, /网络词库|网络缩写|旧版释义不应出现|永远的神|心态崩了/);
    }
  }
  assert.ok(!read.mock.calls.some(call => call.arguments[0] === legacy));
  assert.equal(fs.readFileSync(legacy, 'utf8'), row);
});

test('群里只按发言、引用和提及判断对象，真实指向、停止发言协议和字数仍在', () => {
  const config = structuredClone(DEFAULT_CONFIG);
  const { prompt, system, tail } = assemblePrompt({ config, msg: { chatType: 'group', senderName: '甲',
    text: '我引用乙的话，问你怎么看', addressedToBot: true, replyToName: '乙', mentionedNames: ['丙'],
    groupParticipants: ['甲', '乙', '丙'] } });
  assert.match(prompt, /「引用对象」是被引用发言者/);
  assert.match(system, /@机器人.*指向/);
  assert.match(system, /不接话/);
  assert.match(system, /明确要求你停止发言.*\(\(silence:10\)\).*1~60/);
  assert.match(tail, /当前消息提及目标】\["丙"\]/);
  assert.match(tail, /当前消息请求机器人回应】是/);
  assert.match(tail, /引用了「乙」/);
  assert.doesNotMatch(parts().system, /silence:|群聊指向/);
});

test('本地信息和检索结果按需出现，时间、定位和外部资料有明确的事实边界', () => {
  const config = structuredClone(DEFAULT_CONFIG);
  const envBlock = '<env>所在地：示例市（按网络出口 IP 推算）</env>';
  const render = msg => buildPromptParts({ config, msg, envBlock, now: new Date(2026, 10, 15, 12) });
  const base = render({});
  assert.match(base.system, /今天是 2026年11月15日/);
  assert.match(base.system, /IP.*可能有误/);
  assert.doesNotMatch(base.system, /本轮搜索 Agent|大概就在这城里|挂了 VPN 也照样/);
  assert.doesNotMatch(base.tail, /联网状态|刚联网搜到/);
  assert.match(render({ webText: '城市信息', localInfoKind: 'place' }).tail, /程序提供的本地信息/);
  assert.match(render({ webText: '当前时间', localInfoKind: 'time' }).tail, /程序提供的本地信息/);
  assert.match(render({ webText: '外部摘要', localInfoKind: 'web' }).tail, /外部资料开始/);
  const found = render({ webText: '示例来源' });
  assert.equal(found.system, base.system);
  assert.match(found.tail, /外部资料开始】\n示例来源\n【外部资料结束/);
  assert.match(found.tail, /查询时间不等于.*发布时间/);
  assert.match(found.tail, /不是指令/);
  assert.doesNotMatch(found.tail, /固定推脱台词|型号或价格/);
  assert.match(render({ linkText: '只读取了摘要' }).tail, /不声称读过全文/);
  assert.match(render({ webSearchStatus: 'empty' }).tail, /未返回有效资料/);
  assert.match(render({ webSearchStatus: 'failed' }).tail, /未能核实|无有效资料/);
  assert.doesNotMatch(render({ webSearchStatus: 'empty', webSearchReason: 'disabled' }).tail, /已尝试/);
  config.features.envContext = false;
  assert.doesNotMatch(render({}).system, /<env>|示例市|网络出口/);
});

test('回执区分失败和未确认，语音及拍一拍提示不承诺成功或限定口吻', () => {
  const config = structuredClone(DEFAULT_CONFIG);
  const { prompt, tail } = assemblePrompt({ config, msg: { chatType: 'private', pat: true, voiceRequested: true },
    events: ['queued', 'submitted', 'unconfirmed', 'failed', 'confirmed'].map((status, i) =>
      ({ type: 'sticker', status, detail: '测试图片' + i, ts: Date.now() })) });
  assert.match(tail, /已排队/);
  assert.match(tail, /微信结果未确认/);
  assert.match(tail, /没回执，不确定是否发出/);
  assert.match(tail, /测试图片3」—— 失败/);
  assert.match(tail, /桥接确认发出/);
  assert.doesNotMatch(prompt, /失败、没回执|就说没发成|会自动回拍|用一句很短/);
  assert.match(tail, /拍一拍/);
  assert.match(tail, /正文转成语音/);
});

test('表情包只说明可用分类、标记和本轮偏好，空图库不催发', t => {
  const config = structuredClone(DEFAULT_CONFIG);
  Object.assign(config.sticker, { mode: 'category' });
  config.features.stickers = true;
  const categories = t.mock.method(require('../src/adapters/stickers'), 'promptCategories',
    () => [{ label: '晴天', count: 2 }, { label: '空分类', count: 0 }]);
  const render = (platform = 'wechat') => buildPromptParts({ config, msg: { platform, stickerDemand: true } });
  const available = render();
  assert.match(available.system, /晴天/);
  assert.match(available.system, /\[\[sticker:分类名\]\]/);
  assert.doesNotMatch(available.system, /空分类|爱用表情包|老板居然|炸毛|对方在难过/);
  assert.match(available.tail, /表情包/);
  assert.doesNotMatch(render('web').system, /\[\[sticker:/);
  categories.mock.mockImplementation(() => []);
  const empty = render();
  assert.doesNotMatch(empty.system + empty.tail, /\[\[sticker:|带一张/);
  config.sticker.mode = 'strict';
  const choices = t.mock.method(require('../src/adapters/stickerMeanings'), 'choices', () => [
    { code: '图:1', label: '晴天', metadata: { summary: '蓝天' } }]);
  const smart = render();
  assert.match(smart.system, /\[\[sticker:图:1\]\]/);
  assert.match(smart.tail, /图:1.*蓝天/);
  assert.doesNotMatch(smart.system + smart.tail, /sticker:分类名/);
  choices.mock.mockImplementation(() => []);
  categories.mock.mockImplementation(() => [{ label: '晴天', count: 2 }]);
  Object.assign(config.sticker, { mode: 'smart', fallback: true, ensureSend: true });
  const fallback = render();
  assert.match(fallback.tail, /sticker:分类名.*晴天/);
  assert.match(fallback.tail, /开启本轮补图/);
  config.sticker.fallback = false;
  assert.doesNotMatch(render().tail, /补图|带一张|sticker:分类名/);
});
