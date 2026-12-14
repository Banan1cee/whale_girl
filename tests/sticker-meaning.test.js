'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const { startServer } = require('../server');
const { buildPromptParts } = require('../src/persona');
const { DEFAULT_CONFIG } = require('../src/infra/config');
const { validate } = require('../src/infra/configSchema');
const events = require('../src/core/events');
const vectors = require('../src/core/stickerVectors');
const manifest = require('../assets/stickers/manifest.json');

const gif = Buffer.from('R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==', 'base64');
const msg = { platform: 'wechat', chatType: 'private', chatId: 'fixture', senderId: 'fixture', text: '快夸夸我，我考过啦' };

async function fixture(t, { presets = false, ...settings } = {}) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'sticker-meaning-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true, maxRetries: 6, retryDelay: 60 }));
  if (presets) {
    const dir = path.join(root, 'assets/stickers');
    fs.mkdirSync(dir, { recursive: true });
    for (const name of ['manifest.json', ...manifest.files.map(row => row.file)]) {
      fs.mkdirSync(path.dirname(path.join(dir, name)), { recursive: true });
      fs.copyFileSync(path.join(__dirname, '../assets/stickers', name), path.join(dir, name));
    }
  }
  fs.writeFileSync(path.join(root, 'config.json'), JSON.stringify({
    watchConfig: false, log: { level: 'error' }, features: { stickers: true, envContext: false, mediaCleanup: false },
    env: { autoDetect: false }, agentTools: { enabled: false }, links: { enabled: false },
    sticker: { demandChance: 1, ...settings },
    server: { host: '127.0.0.1', port: 0, openBrowser: false },
    gateway: { wechat: { enabled: true, inboundToken: 'sticker-fixture', outboundUrl: '' } },
  }));
  const inst = await startServer({ root, env: { WHALE_TEST_NO_SHELL: '1', WHALE_LOG_FILE: '' }, port: 0, openBrowser: false });
  t.after(() => inst.close());
  const { config, stickerService: service, bot } = inst.runtime;
  // 只替换外部能力，保留真实的决策、提示词、标记剥离、网关、领取与回执。
  bot.searchForChat = async () => ({ status: 'empty', text: '' });
  const prompts = [];
  let reply;
  bot.llm = { model: 'fixture', isMock: false, async complete(input) {
    prompts.push(input);
    return typeof reply === 'function' ? reply(input) : reply;
  } };
  for (let i = 0; i < 250 && service.maintenance.phase !== 'done'; i++) await new Promise(resolve => setTimeout(resolve, 10));
  assert.equal(service.maintenance.phase, 'done');
  const request = async (endpoint, body) => {
    const route = endpoint.startsWith('/') ? endpoint : '/api/stickers/' + endpoint;
    const res = await fetch(inst.url + route, {
      method: body === undefined ? 'GET' : 'POST',
      headers: { 'Content-Type': 'application/json', 'x-bot-token': 'sticker-fixture', 'x-whale-bridge': '1' },
      body: JSON.stringify(body),
    });
    const data = await res.json();
    assert.equal(res.status, 200, route + ' ' + data.error);
    return data;
  };
  const items = async () => (await request('status')).emotions.flatMap(e => e.items);
  const upload = async (name = '自定义.gif', bytes = gif) => {
    const result = await request('upload', { emotion: 'happy', files: [{ name, data: bytes.toString('base64') }] });
    return (await items()).find(item => item.name === result.uploaded[0].name);
  };
  const save = (item, metadata) => request('meaning', { emotion: 'happy', name: item.id, hash: item.hash,
    ...(metadata ? { metadata } : { reset: true }) });
  const chat = async (text, response, id = msg.chatId) => {
    reply = response;
    const data = await request('/webhook/wechat', { chat_id: id, sender_id: id, text });
    assert.equal(data.action, 'reply', data.reason);
    return data;
  };
  const ledger = (id = msg.chatId) => bot.store.events('wechat:u:' + id, 12);
  const settle = async (job, status) => {
    assert.equal((await request('claim', { id: job.id })).item.status, 'sending');
    await request('ack', { id: job.id, status });
  };
  return { service, config, request, items, upload, save, chat, prompts, ledger, settle };
}

test('旧配置与新安装共用总开关，分类、智能和严格模式都有配置校验', () => {
  const example = require('../config/config.example.json');
  assert.equal(DEFAULT_CONFIG.sticker.mode, 'smart');
  assert.equal(example.sticker.mode, 'smart');
  for (const config of [DEFAULT_CONFIG, example]) {
    assert.equal(config.features.stickers, false);
    assert.equal(config.sticker.fallback, false);
    assert.equal(config.sticker.ensureSend, false);
  }
  for (const mode of ['category', 'smart', 'strict']) assert.deepEqual(validate({ sticker: { mode } }), []);
  assert.deepEqual(validate({ sticker: { mode: 'random', fallback: 'maybe', ensureSend: 2 } })
    .map(e => e.path).sort(), ['sticker.ensureSend', 'sticker.fallback', 'sticker.mode']);
});

test('HTTP 按本轮编号选中官方预设中的夸奖图，回执后才能引用、解释和重发', async t => {
  const { items, config, chat, prompts, ledger, settle } = await fixture(t, { presets: true });
  const library = await items();
  assert.equal(library.filter(i => i.metadata?.meaning).length, manifest.files.length);
  const target = library.find(i => i.hash.startsWith('14e77ef7'));
  const rank = t.mock.method(vectors, 'rank');
  const result = await chat(msg.text, ({ turns }) => {
    const line = turns.at(-1).content.split('\n').find(s => /^图:[1-3] /.test(s) && s.includes('太棒了'));
    return '厉害呀 [[sticker:' + line?.split(' ')[0] + ']]';
  });
  assert.equal(prompts.length, 1);
  assert.equal(rank.mock.callCount(), 1);
  const { system, turns } = prompts[0];
  const tail = turns.at(-1).content;
  assert.match(system, /\[\[sticker:图:/);
  assert.doesNotMatch(system, /【本轮可选表情】|太棒了/);
  const candidates = tail.match(/^图:[1-3] .+$/gm) || [];
  assert.ok(candidates.length >= 1 && candidates.length <= 3);
  assert.ok(candidates.every(s => s.length <= 160));
  assert.doesNotMatch(tail, /whale-[a-f0-9]+\.png|[a-f0-9]{64}|base64|vector/);
  assert.equal(result.reply, '厉害呀');
  assert.equal(result.sticker?.path, target.path);
  assert.equal(result.stickerChoice, undefined);
  assert.equal(ledger()[0].status, 'queued');
  assert.equal(ledger()[0].imageId, undefined);
  assert.doesNotMatch(events.formatBlock(ledger(), { explain: true }), /太棒了/);
  await settle(result.sticker, 'confirmed');
  assert.equal(ledger().length, 1);
  const [sent] = ledger();
  assert.equal(sent.status, 'confirmed');
  assert.equal(sent.imageId, target.id);
  assert.equal(sent.imageHash, target.hash);
  assert.equal(sent.meaning, target.metadata.meaning);
  assert.deepEqual(sent.visibleText, target.metadata.visibleText);
  assert.doesNotMatch(JSON.stringify(sent), /vector|抱抱/);
  assert.equal(ledger('other').length, 0);
  await chat('刚才那张表情什么意思，图上写了什么字', '我在夸你呢');
  const followup = prompts.at(-1).turns.at(-1).content;
  assert.match(followup, /表情包「.*太棒了.*桥接确认发出/);
  assert.doesNotMatch(followup, /【本轮可选表情】|whale-[a-f0-9]+\.png/);
  const repeat = await chat('刚才那张再发一遍');
  assert.equal(repeat.sticker?.path, target.path);
  assert.equal(repeat.stickerOnly, true);
  await settle(repeat.sticker, 'confirmed');
  fs.unlinkSync(target.path);
  assert.equal((await chat('再发刚才那张')).sticker, undefined);
  assert.equal(buildPromptParts({ config, msg: { ...msg, text: '我想要一个拥抱' } })
    .stickerChoices[0].hash.slice(0, 8), 'dc83bf34');
});

const praise = { summary: '举起拇指', meaning: '夸奖对方', intent: ['夸奖'], visibleText: ['真棒！'] };

test('HTTP 手写、修改和清除标注。模型选图期间同名文件被替换，即使允许回退也不能换图', async t => {
  const { chat, items, save, upload, request, service, prompts } = await fixture(t, { fallback: true, ensureSend: true });
  const item = await upload();
  assert.equal(item.metadata.source, 'pending');
  await save(item, { meaning: '炸鸡好吃' });
  assert.equal((await items())[0].metadata.meaning, '炸鸡好吃');
  await save(item);
  assert.equal((await items())[0].metadata.source, 'pending');
  await save(item, praise);
  await upload('另一张.gif', Buffer.from(gif).fill(13, 13, 14));
  const result = await chat('夸夸我', () => {
    fs.writeFileSync(item.path, Buffer.from(gif).fill(42, 13, 14));
    return '当然值得表扬 [[sticker:图:1]]';
  });
  assert.match(prompts[0].turns.at(-1).content, /图:1 .*夸奖对方/);
  assert.equal(result.sticker, undefined);
  assert.equal(service.jobs.size, 0);
  await request('rescan', {});
  assert.equal((await items()).find(i => i.id === item.id).metadata.source, 'pending');
});

test('HTTP 智能模式保留模型不发的选择，错误编号、分类标记及修改过的标注不触发补图', async t => {
  const { chat, config, save, upload, service } = await fixture(t, { fallback: true });
  const item = await upload();
  await save(item, praise);
  assert.equal((await chat('快夸夸我', '是你应得的')).sticker, undefined);
  config.sticker.ensureSend = true;
  assert.equal((await chat('表扬我', '给你鼓掌 [[sticker:图:999]]', 'invalid')).sticker, undefined);
  assert.equal((await chat('夸夸我', '送你小红花 [[sticker:开心]]', 'category')).sticker, undefined);
  const result = await chat('夸夸我', async () => {
    await save(item, { meaning: '已经改成别的含义' });
    return '真厉害 [[sticker:图:1]]';
  }, 'changed');
  assert.equal(result.sticker, undefined);
  assert.equal(service.jobs.size, 0);
});

test('HTTP strict 只接受明确合适的候选，无候选时分类、直接索图与补图都不能绕过筛选', async t => {
  const { chat, upload, save, prompts, settle } = await fixture(t, { mode: 'strict', fallback: true, ensureSend: true });
  const item = await upload();
  await save(item, praise);
  assert.equal((await chat('明天几点开会', '让我看看 [[sticker:开心]]')).sticker, undefined);
  assert.doesNotMatch(prompts[0].turns.at(-1).content, /【本轮可选表情】|sticker:分类名/);
  assert.equal((await chat('给我发个表情包', '没找到合适的', 'generic')).sticker, undefined);
  const result = await chat('夸夸我', '太厉害了 [[sticker:图:1]]', 'specific');
  assert.equal(result.sticker?.path, item.path);
  await settle(result.sticker, 'confirmed');
});

test('HTTP 失败和未确认均没有已发快照，追问和要求重发不能误用候选', async t => {
  const { chat, save, upload, ledger, settle } = await fixture(t, { ensureSend: true, fallback: true });
  await save(await upload(), praise);
  for (const status of ['failed', 'unconfirmed']) {
    const result = await chat('夸夸我', '值得表扬', status);
    assert.ok(result.sticker?.id);
    await settle(result.sticker, status);
    const [event] = ledger(status);
    assert.equal(event.status, status);
    assert.equal(event.imageHash, undefined);
    assert.doesNotMatch(events.formatBlock([event], { explain: true }), /夸奖对方|真棒/);
    assert.equal((await chat('刚才那张再发一遍', '没有确认的记录', status)).sticker, undefined);
  }
});

test('HTTP 未标注的图库只在显式允许 smart 回退或旧分类模式时按分类发图', async t => {
  const { chat, upload, config, settle, prompts } = await fixture(t);
  const item = await upload();
  assert.equal((await chat('好开心', '我也开心 [[sticker:开心]]')).sticker, undefined);
  config.sticker.fallback = true;
  const fallback = await chat('好开心', '一起笑吧 [[sticker:开心]]', 'fallback');
  assert.equal(fallback.sticker?.path, item.path);
  await settle(fallback.sticker, 'confirmed');
  config.sticker.mode = 'category';
  const old = await chat('好开心', '开心就好 [[sticker:开心]]', 'legacy');
  assert.equal(old.sticker?.path, item.path);
  assert.match(prompts.at(-1).system, /sticker:分类名/);
  assert.doesNotMatch(prompts.at(-1).turns.at(-1).content, /【本轮可选表情】/);
});

test('旧图库升级自动识别已有预设，不擅自补回删除的图，用户可主动补齐', async t => {
  const { items, request, service, config } = await fixture(t, { presets: true });
  const [removed, replaced] = await items();
  fs.unlinkSync(removed.path);
  fs.writeFileSync(replaced.path, gif);
  assert.equal(await service.importPresets(), 0);
  assert.equal(fs.existsSync(removed.path), false);
  assert.equal(config.sticker.mode, 'smart');
  assert.equal((await request('import-presets', {})).copied, 1);
  assert.deepEqual(fs.readFileSync(replaced.path), gif);
  const library = await items();
  assert.equal(library.find(i => i.id === removed.id).metadata.source, 'official');
  assert.equal(library.find(i => i.id === replaced.id).metadata.source, 'pending');
  assert.equal((await request('import-presets', {})).copied, 0);
});

test('文件夹与启动器的同图共用含义，禁用后所有副本同时退出候选', async t => {
  const { upload, save, items, request, config } = await fixture(t);
  const first = await upload();
  await save(first, praise);
  const dir = path.resolve(path.dirname(first.path), '..', '我的收藏');
  fs.mkdirSync(dir, { recursive: true });
  fs.copyFileSync(first.path, path.join(dir, '一张.gif'));
  await request('rescan', {});
  const copies = await items();
  assert.equal(copies.length, 2);
  assert.ok(copies.every(i => i.hash === first.hash && i.metadata.meaning === praise.meaning));
  assert.equal(buildPromptParts({ config, msg }).stickerChoices.length, 1);
  await save(first, { ...praise, enabled: false });
  assert.equal(buildPromptParts({ config, msg }).stickerChoices.length, 0);
});
