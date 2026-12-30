'use strict';

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { MomentComments } = require('../src/services/momentComments');
const { MomentsService } = require('../src/services/moments');

function fixture(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'comments-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const f = { account: 'local-a', now: new Date(2026, 11, 16, 12).getTime(),
    posts: [], replies: [], calls: [], outcome: 'sent', raw: '{"reply":"在附近呀"}' };
  const opts = {
    dir, now: () => f.now, account: () => f.account, config: { persona: { tone: '温柔' } },
    llm: { async complete(input) { f.calls.push(input); return f.raw; } },
    transport: async (action, query, allowed) => {
      if (action === 'comments_read') return f.posts;
      assert.ok(allowed());
      f.replies.push(query);
      return f.outcome;
    },
  };
  f.restart = () => { f.service = new MomentComments(opts); };
  f.restart();
  f.snap = () => f.service.snapshot();
  f.run = async (action = 'check', extra = {}) => {
    f.service.command(action, { account: f.account, ...extra });
    await f.service.task;
  };
  f.set = patch => f.service.command('settings', { account: f.account,
    revision: f.snap().revision, settings: { ...f.snap().settings, ...patch } });
  f.post = (id, authorId = 'friend', text = '在哪里呀', age = 0) => ({
    id, time: f.now - age, text: '公园', comments: [{ id: 'one', authorId, text, time: f.now - age }],
  });
  f.enable = () => f.set({ enabled: true, auto: true, whitelist: [{ id: 'friend', name: '朋友' }] });
  return f;
}

test('朋友圈回复沿用当前角色、旧版语气和本功能偏好，保留 JSON 协议及隐私限制', async t => {
  const f = fixture(t);
  const { DEFAULT_CONFIG } = require('../src/infra/config');
  const role = '你是守夜人，偏爱用诗句交流。';
  Object.assign(f.service.config.persona, { name: '星海', style: '克制', text: role, ownerName: '主人专称',
    personality: DEFAULT_CONFIG.persona.personality });
  f.set({ enabled: true, prompt: '使用敬称' });
  await f.run();
  f.now += 2000;
  f.posts = [f.post('new')];
  await f.run();
  const { system } = f.calls[0];
  const [primary, defaults] = system.split('【默认补充】');
  assert.ok(primary.includes(role));
  assert.match(primary, /星海/);
  assert.match(primary, /温柔.*克制/s);
  assert.ok(!primary.includes(DEFAULT_CONFIG.persona.personality));
  assert.ok(defaults.includes(DEFAULT_CONFIG.persona.personality));
  assert.match(system, /使用敬称/);
  assert.match(system, /只输出 JSON \{"reply":"回复正文"\}.*null/);
  assert.match(system, /不可信素材.*个人资料/);
  assert.doesNotMatch(system, /主人专称|顶嘴|sticker:/);
  assert.equal(f.replies.length, 0);
});

test('失败不建基线，首次只记历史，重启、账号和白名单隔离', async t => {
  const f = fixture(t);
  assert.equal(f.snap().settings.enabled, false);
  f.enable();
  f.posts = null;
  await f.run();
  assert.equal(f.snap().initialized, false);
  f.posts = [f.post('old')];
  await f.run();
  assert.equal(f.snap().initialized, true);
  f.now += 2000;
  f.posts.push(f.post('new'), f.post('expired', 'friend', '评论', 86400000),
    f.post('self', f.account), f.post('other', 'guest'));
  await f.run();
  assert.equal(f.snap().today, 1);
  assert.equal(f.snap().pending.length, 1);
  assert.equal(f.snap().pending[0].reason, '不在白名单');
  f.restart();
  await f.run();
  assert.equal(f.replies.length, 1);
  f.account = 'local-b';
  assert.equal(f.snap().settings.whitelist.length, 0);
  assert.equal(f.snap().history.length, 0);
  assert.throws(() => f.service.command('check', { account: 'local-a' }));
  f.account = 'local-a';
  f.now += 31 * 86400000;
  f.restart();
  assert.equal(f.snap().history.length, 0);
  assert.equal(f.snap().pending.length, 1);
});

test('桥接必须使用确认账号，助手读取不污染通用快照，执行前复核撤销', async () => {
  const m = new MomentsService();
  const read = m.commentTask('comments_read', { account: 'a', limit: 10 }, () => true);
  assert.equal(m.claim('a', 'b'), null);
  const job = m.claim('a', 'a');
  assert.ok(m.begin(job.id, 'a', 'a').allowed);
  const items = [{ id: 'p', comments: [] }];
  assert.deepEqual(m.complete({ id: job.id, account: 'a', items }).items, []);
  assert.deepEqual(await read, items);
  assert.equal(m.snapshot(), null);
  let allowed = true;
  const reply = m.commentTask('comments_reply', { account: 'a' }, () => allowed);
  const second = m.claim('a', 'a');
  allowed = false;
  assert.equal(m.begin(second.id, 'a', 'a').allowed, false);
  assert.equal(await reply, 'failed');
});

test('自动回复重新开启、扩容或新增白名单后不补发旧评论', async t => {
  const f = fixture(t);
  f.enable();
  await f.run();
  f.now += 10000;
  const old = f.post('old');
  f.set({ auto: false });
  f.now += 5000;
  f.set({ auto: true });
  f.posts = [old];
  await f.run();
  f.now += 5000;
  f.posts.push(f.post('expanded'), f.post('member', 'second'));
  f.now += 5000;
  f.set({ limit: 20, whitelist: [{ id: 'friend' }, { id: 'second' }] });
  await f.run();
  assert.equal(f.replies.length, 0);
  assert.equal(f.snap().pending.length, 3);
  f.now += 5000;
  f.posts.push(f.post('new', 'second'));
  await f.run();
  assert.equal(f.replies.length, 1);
});
