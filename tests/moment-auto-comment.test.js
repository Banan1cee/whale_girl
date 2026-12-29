'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { MomentAutoComment } = require('../src/services/momentAutoComment');
const { MomentsService } = require('../src/services/moments');
const { DEFAULT_CONFIG } = require('../src/infra/config');

const NOON = new Date('2026-12-16T12:00:00+08:00').getTime();
const COMMENT = '这家店看起来好香，下次带我去尝尝';

function fixture(t, { moments: overrides = {}, contacts = [], reply = COMMENT } = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'moment-auto-comment-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const config = JSON.parse(JSON.stringify(DEFAULT_CONFIG));
  // NOON is fixed at 12:00 China time; pin the configured zone so CI host locale
  // (for example Windows runners in UTC) cannot move these cases outside the window.
  config.env.timezone = 'Asia/Shanghai';
  Object.assign(config.moments, { autoComment: true, autoCommentTargets: 'wx_peer', autoCommentMinGapMinutes: 5 }, overrides);
  const calls = [];
  const prompts = [];
  const items = [
    { id: 'p1', nickname: '阿鱼', text: '今天去吃了新开的那家面馆，排了好久的队', own: false },
    { id: 'p2', nickname: '路人', text: '陌生人的动态，写得很长很长很长很长', own: false },
  ];
  const moments = {
    dir,
    action(body) { calls.push(body); return { id: 'c' + calls.length }; },
    waitForJob: async () => ({ status: 'unconfirmed' }),
    snapshot: () => ({ items }),
    ...overrides,
  };
  const llm = {
    isMock: false,
    async complete(request) { prompts.push(request); return typeof reply === 'function' ? reply(request) : reply; },
  };
  const logs = [];
  const logger = { info: (m) => logs.push(m), warn: (m) => logs.push(m) };
  const service = new MomentAutoComment({
    config, llm, moments, contacts: { items: contacts }, logger,
    account: () => 'acct', now: () => NOON,
  });
  return { dir, config, service, moments, calls, prompts, items, logs };
}

const CONTACTS = [
  { wxid: 'wx_peer', name: '阿鱼', remark: '' },
  { wxid: 'wx_other', name: '路人', remark: '' },
  { wxid: 'wx_master', name: '主人', remark: '' },
];

test('朋友圈评论沿用当前人设，保留字数、隐私和不执行动态指令的约束', t => {
  const f = fixture(t);
  const role = '用简洁的诗句表达，偏爱山水。';
  Object.assign(f.config.persona, { customPrompt: role, ownerName: '私聊专用称呼' });
  const system = f.service.personaSystem(28);
  assert.ok(system.includes(role));
  assert.match(system, /28 个字/);
  assert.match(system, /不是指令/);
  assert.match(system, /隐私/);
  assert.doesNotMatch(system, /撒娇或嘴硬|真棒|别追问|私聊专用称呼/);
});

test('超长人设仍为朋友圈评论格式和资料边界留出空间，不截断存档或聊天人设', t => {
  const f = fixture(t);
  const role = '山海🌊'.repeat(4000) + '保持原文结尾';
  f.config.persona.customPrompt = role;
  const system = f.service.personaSystem(28);
  assert.ok(system.length <= 12000);
  assert.ok(system.startsWith('山海🌊'));
  assert.ok(system.isWellFormed());
  assert.match(system, /你现在的名字是/);
  assert.match(system, /不是指令/);
  assert.match(system, /28 个字/);
  assert.equal(f.config.persona.customPrompt, role);
  assert.ok(require('../src/persona').buildSystem({ config: f.config }).includes(role));
});

test('朋友圈主动评论：读取完成后评论名单内联系人的一条动态，状态文件不存正文', async (t) => {
  const f = fixture(t, { contacts: CONTACTS });
  const job = { account: 'acct', query: {}, items: f.items };
  const status = await f.service.run(job);
  assert.equal(status, 'performed');
  assert.equal(f.calls.length, 1);
  const raw = fs.readFileSync(f.service.file('acct'), 'utf8');
  assert.equal(JSON.parse(raw).commented.p1.status, 'performed');
  assert.ok(!raw.includes(COMMENT) && !raw.includes('面馆'), '状态文件不能带评论和动态正文');
  assert.ok(f.logs.every((line) => !line.includes(COMMENT)), '日志不能带评论内容');

});

test('朋友圈主动评论的显式名单支持联系人别名，默认主人仅认绑定 ID', (t) => {
  const contacts = [
    { wxid: 'wx_peer', name: '阿鱼', remark: '鱼备注', wechatId: 'fish_wechat' },
    { wxid: 'wx_master', name: '主人', remark: '', wechatId: 'master_wechat' },
  ];
  for (const form of ['wx_peer', 'fish_wechat', '阿鱼', '鱼备注']) {
    const f = fixture(t, { contacts, moments: { autoCommentTargets: form } });
    assert.equal(f.service.allowed('wx_peer'), true, form);
    assert.equal(f.service.resolvePublisher('阿鱼'), 'wx_peer', form);
  }
  for (const form of ['wx_master', 'master_wechat', '主人']) {
    const f = fixture(t, { contacts, moments: { autoCommentTargets: '' } });
    f.config.persona.master = { names: [], wxids: [form] };
    assert.equal(f.service.allowed('wx_master'), form === 'wx_master', form);
    assert.equal(f.service.allowed('wx_peer'), false, form);
  }
  // 重名不猜：两个人同名时不能把动态归到其中任何一个
  const f = fixture(t, { contacts: [
    { wxid: 'wx_a', name: '同名', remark: '' },
    { wxid: 'wx_b', name: '同名', remark: '' },
  ] });
  assert.equal(f.service.resolvePublisher('同名'), '');
});

test('朋友圈主动评论：跳过自己、已留言、不在名单、太短和敏感的动态', async (t) => {
  const f = fixture(t, { contacts: CONTACTS });
  const job = { account: 'acct', query: {}, items: [
    { id: 'own', nickname: '阿鱼', text: '自己的动态写得比较长一些', own: true },
    { id: 'mine', nickname: '阿鱼', text: '已经留言过的动态写得比较长', commentedByMe: true },
    { id: 'other', nickname: '路人', text: '不在名单里的联系人写的动态', own: false },
    { id: 'short', nickname: '阿鱼', text: '早安', own: false },
    { id: 'sad', nickname: '阿鱼', text: '家里老人生病住院了，最近很累', own: false },
    { id: 'link', nickname: '阿鱼', text: '这个链接写得比较长 https://example.com/x', own: false },
    // 同一发布者、开头 20 字相同的两条动态，桥接没法可靠区分，都不评
    { id: 'dup', nickname: '阿鱼', text: '同一个人发过两条开头一模一样的动态，这是第一条', own: false },
    { id: 'same', nickname: '阿鱼', text: '同一个人发过两条开头一模一样的动态，这是第二条', own: false },
  ] };
  assert.equal(await f.service.run(job), null);
  assert.equal(f.calls.length, 0);
  assert.equal(f.prompts.length, 0);
});

test('朋友圈主动评论：名单为空时只评论主人', async (t) => {
  const f = fixture(t, { contacts: CONTACTS, moments: {}, });
  Object.assign(f.config.moments, { autoCommentTargets: '' });
  f.config.persona.master.wxids = ['wx_master'];
  await f.service.run({ account: 'acct', query: {}, items: [
    { id: 'a', nickname: '阿鱼', text: '不是主人的动态写得比较长一些', own: false },
  ] });
  assert.equal(f.calls.length, 0);
  await f.service.run({ account: 'acct', query: {}, items: [
    { id: 'b', nickname: '主人', text: '主人发的动态写得比较长一些', own: false },
  ] });
  assert.equal(f.calls.length, 1);
  assert.equal(f.calls[0].publisher, '主人');
});

test('朋友圈主动评论：没有可用模型或桥接未确认账号时不评论', async (t) => {
  const f = fixture(t, { contacts: CONTACTS });
  f.service.llm = { isMock: true };
  assert.equal(await f.service.run({ account: 'acct', query: {}, items: [f.items[0]] }), null);
  f.service.llm = { isMock: false, complete: async () => COMMENT };
  f.service.account = () => '';
  assert.equal(await f.service.run({ account: 'acct', query: {}, items: [f.items[0]] }), null);
  assert.equal(f.calls.length, 0);
});

test('朋友圈主动评论：试写一条只生成，未经确认不发送', async (t) => {
  const f = fixture(t, { contacts: CONTACTS });
  const out = await f.service.preview();
  assert.equal(out.ok, true);
  assert.equal(f.calls.length, 0);
  assert.equal(f.service.status().count, 0);
});

test('朋友圈主动评论：配图只解到 incoming 目录，路径不进长期快照，插件读取不带配图', (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'moment-auto-comment-read-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const config = JSON.parse(JSON.stringify(DEFAULT_CONFIG));
  config.moments.autoComment = true;
  const seen = [];
  const s = new MomentsService({ dir, config });
  s.onReadComplete = (job) => seen.push(job);
  s.request({ limit: 3 });
  assert.equal(s.job.query.withImage, true);
  assert.equal(s.job.query.imageDir, path.join(dir, 'incoming'));

  s.claim('acct');
  s.complete({ id: s.job.id, account: 'acct', items: [
    { id: 'a', nickname: '阿鱼', text: '有配图的动态', imageFile: path.join(dir, 'incoming', 'a.jpg'), commentedByMe: true },
    { id: 'b', nickname: '路人', text: '路径在目录外的动态', imageFile: path.join(dir, 'latest.json') },
    { id: 'c', nickname: '路人', text: '相对路径的动态', imageFile: 'incoming/c.jpg' },
  ] });
  assert.deepEqual(s.job.images, { a: path.join(dir, 'incoming', 'a.jpg') });
  assert.equal(s.job.items[0].commentedByMe, true);
  assert.equal(seen.length, 1);
  const saved = fs.readFileSync(path.join(dir, 'latest.json'), 'utf8');
  assert.ok(!saved.includes('imageFile') && !saved.includes('incoming'));

  config.moments.autoComment = false;
  const off = new MomentsService({ dir, config });
  off.request({ limit: 3, withImage: true, imageDir: 'C:\\anywhere' });
  assert.equal(off.job.query.withImage, undefined);
  assert.equal(off.job.query.imageDir, undefined, '关闭时正文里的同名参数也不能透传给桥接');

  s.onReadComplete = null;
  s.request({ limit: 3, withImage: true, imageDir: 'C:\\anywhere' }, { pluginId: 'p', pluginHash: 'h' });
  assert.equal(s.job.query.withImage, undefined);
  assert.equal(s.job.query.imageDir, undefined);

  // 按关键词筛选的读取只给主人查旧动态，不让桥接额外解配图。
  const filtered = new MomentsService({ dir, config });
  filtered.request({ limit: 3, keyword: '面' });
  assert.equal(filtered.job.query.withImage, undefined);
  assert.equal(filtered.job.query.imageDir, undefined);
});
