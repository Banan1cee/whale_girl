'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { Store } = require('../src/memory/store');
const { extractEpisode } = require('../src/memory/extractor');
const { readSubjects } = require('../src/memory/recordStore');

const key = 'wechat:g:demo';
const speakers = [{ uid: 'a', name: '甲' }, { uid: 'b', name: '乙' }];
const messages = [
  { role: 'user', id: 'm1', uid: 'a', text: '开始聊项目' },
  { role: 'assistant', id: 'm2', text: '猜一下' },
  { role: 'user', id: 'm3', uid: 'b', text: '经常整理进度' },
  { role: 'user', id: 'm4', uid: 'b', text: '每天都要记进度' },
];

function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'memory-evidence-'));
  const store = new Store({ file: path.join(root, 'data', 'store.json') });
  t.after(() => {
    store.close();
    fs.rmSync(root, { recursive: true, force: true });
  });
  return store;
}

function model(fields) {
  return { isMock: false, complete: async () => JSON.stringify({ summary: '聊项目', ...fields }) };
}

test('事实与性格落盘来源只含本人的有效证据，不拿群里第一位发言人当来源', async t => {
  const store = fixture(t);
  for (const message of messages) store.appendMessage(key, message);
  const llm = model({
    facts: [{ uid: 'b', text: '每天记进度', evidence: ['msg_1', 'msg_2', 'msg_4', 'msg_4'] }],
    traits: [{ uid: 'b', text: '有条理', evidence: ['msg_1', 'msg_3', 'msg_4'] }],
  });
  await store.closeEpisode(key, { llm });
  store.reloadFromDisk();
  const rows = readSubjects(store.memoryDir, 'b');
  const fact = rows.find(r => r.kind === 'preference');
  const trait = rows.find(r => r.kind === 'trait');
  assert.deepEqual(fact.source, { chatId: key, messageIds: ['msg_4'] });
  assert.deepEqual(trait.source, { chatId: key, messageIds: ['msg_3', 'msg_4'] });
  assert.deepEqual(trait.meta.evidence, trait.source.messageIds);
  assert.equal(readSubjects(store.memoryDir, 'a').length, 0);
});

test('未知发言人和未署名的群聊事实不自动归给最后说话的人', async () => {
  const llm = model({
    facts: [
      { uid: 'unknown', text: '未知身份', evidence: 'm4' },
      { text: '未署名', evidence: 'm3' },
      { uid: 'b', text: '有证据', evidence: 'm3' },
    ],
    traits: [{ uid: 'unknown', text: '误归属', evidence: ['m3', 'm4'] }],
  });
  const result = await extractEpisode({ messages, speakers, llm });
  assert.deepEqual(result.facts.map(f => f.text), ['有证据']);
  assert.deepEqual(result.traits, []);
});

test('只有性格字段时也核验两条本人证据，不把有效观察当成解析失败', async () => {
  const result = await extractEpisode({
    messages, speakers,
    llm: model({ summary: '', traits: [{ uid: 'b', text: '细心', evidence: ['m3', 'm4'] }] }),
  });
  assert.deepEqual(result.traits.map(item => item.text), ['细心']);
});

test('规则兜底不会把无身份用户说的话分发给本段每个人', async t => {
  const store = fixture(t);
  store.appendMessage(key, { role: 'user', text: '我喜欢草莓' });
  store.appendMessage(key, { role: 'user', uid: 'a', text: '聊点水果吧' });
  store.appendMessage(key, { role: 'user', uid: 'b', text: '收到' });
  await store.closeEpisode(key);
  for (const { uid } of speakers) {
    assert.deepEqual(readSubjects(store.memoryDir, uid).filter(r => r.kind === 'preference'), []);
  }
});

test('两人或助手共用同一历史消息 ID 时不能拿它证明本人偏好', async () => {
  for (const extra of [{ role: 'user', uid: 'a' }, { role: 'assistant' }]) {
    const result = await extractEpisode({
      messages: [...messages, { ...extra, text: '另一条同号消息', id: 'm3' }],
      speakers,
      llm: model({ facts: [{ uid: 'b', text: '误归属', evidence: ['m3'] }] }),
    });
    assert.deepEqual(result.facts, []);
  }
});

test('替换已有偏好也要拒绝一次性行为和错引其他主体的旧事实', async () => {
  const result = await extractEpisode({
    messages: [...messages, { role: 'user', uid: 'b', id: 'm5', text: '我今天喝了一杯咖啡' }],
    speakers,
    existingFacts: { b: [{ id: 'self', subject: 'self' }, { id: 'other', subject: 'partner' }] },
    llm: model({ facts: [
      { uid: 'b', operation: 'replace', key: 'drink', text: '喜欢咖啡', evidence: ['m5'], supersedesIds: ['self'] },
      { uid: 'b', operation: 'replace', key: 'drink', text: '喜欢茶', evidence: ['m3'], supersedesIds: ['other'] },
    ] }),
  });
  assert.deepEqual(result.facts, []);
});
