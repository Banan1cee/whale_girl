'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const { Store } = require('../src/memory/store');
const compression = require('../src/memory/compression');
const extractor = require('../src/memory/extractor');
const { readTimeline, readSubjects } = require('../src/memory/recordStore');

const marker = '失败诊断占位符';
const messages = [
  { id: 'msg_1', seq: 1, role: 'user', uid: 'u', text: '正在谈论午饭的计划' },
  { id: 'msg_2', seq: 2, role: 'assistant', error: true, text: marker, msgId: 'care:error' },
  { id: 'msg_3', seq: 3, role: 'assistant', text: '好啊' },
  { id: 'msg_4', seq: 4, role: 'user', uid: 'u', error: true, text: '我喜欢草莓' },
];
const valid = [messages[0], messages[2]];
const errors = [messages[1], messages[3]];
const options = { hardTrigger: 1, recentLow: 1, compressChunk: 300 };
const chat = (rows = messages) => ({ messages: rows, summary: { text: '', segments: [], coveredThroughSeq: 0 } });
function clean(text) {
  assert.doesNotMatch(text, /失败诊断占位符|草莓/);
}

test('错误行不占最近对话的条数与预算，即使指定错误行是当前消息也不加入', () => {
  assert.deepEqual(compression.recentSince(chat()), valid);
  assert.equal(compression.recentTokens(chat()), compression.recentTokens(chat(valid)));
  assert.deepEqual(compression.recentForPrompt(chat(), { currentSeq: 4, maxCount: 2 }).messages, valid);
  assert.deepEqual(compression.takeChunk(messages, 1000).chunk, valid);
});

test('同步和离线抽取式摘要跳过错误行，不把最后一条错误覆盖为有效原文', () => {
  clean(extractor.extractiveSummary(messages));
  assert.equal(extractor.extractiveSummary(errors), '');
  assert.deepEqual(extractor.lightweightCandidates(errors), []);
  const data = chat();
  const result = compression.compressSync(data, options);
  assert.equal(result.chunks, 1);
  clean(data.summary.text);
  assert.match(data.summary.text, /午饭/);
  assert.equal(data.summary.coveredThroughSeq, 3);
});

test('异步压缩、预热、直接摘要与话题抽取都不能把失败回复发送给模型', async () => {
  const sent = [];
  const llm = { complete: async ({ turns }) => {
    sent.push(turns[0].content);
    return JSON.stringify({ summary: '午饭', facts: [{ uid: 'u', text: '无效', evidence: ['msg_4'] }] });
  } };
  assert.equal(await compression.llmSummary(messages, llm), '午饭');
  const data = chat();
  await compression.compressAsync(data, { ...options, llm, requireLlm: true });
  assert.equal(await compression.prepareSoft(chat(), { ...options, llm, softTrigger: 1 }), true);
  const out = await extractor.extractEpisode({ messages, llm, speakers: [{ uid: 'u', name: '甲' }] });
  assert.equal(sent.length, 4);
  for (const payload of sent) {
    clean(payload);
    assert.match(payload, /好啊/);
  }
  assert.deepEqual(out.facts, []);
  assert.equal(data.summary.coveredThroughSeq, 3);
});

test('全是失败行时不调用模型，不生成摘要或推进覆盖进度', async () => {
  let requests = 0;
  const llm = { complete: async () => { requests++; return '{"summary":"错误摘要"}'; } };
  const data = chat(errors);
  await compression.llmSummary(errors, llm);
  await compression.compressAsync(data, { ...options, llm });
  await compression.prepareSoft(data, { llm, softTrigger: 1 });
  const out = await extractor.extractEpisode({ messages: errors, llm, speakers: [{ uid: 'u' }] });
  assert.equal(requests, 0);
  assert.equal(data.summary.coveredThroughSeq, 0);
  assert.equal(out.summary, '');
  assert.deepEqual(out.facts, []);
});

test('重启及关闭话题后仍保留原始错误行，但不会用于召回、主动联系或人物档案', async t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'memory-errors-'));
  const open = () => new Store({ file: path.join(root, 'data', 'store.json') });
  let store = open();
  t.after(() => {
    store.close();
    fs.rmSync(root, { recursive: true, force: true });
  });
  for (const row of messages) store.appendMessage('chat', row);
  // 旧版本已把末尾错误行计入话题范围。重新加载后仍须以最后一条有效消息为准。
  store.chatStore.chats.get('chat').meta.episode.messageSeqTo = messages.at(-1).seq;
  store.markDirty('chat');
  store.close();
  store = open();
  assert.equal(store.messages('chat').filter(r => r.error).length, 2);
  assert.deepEqual(store.recentCareMessages('chat'), []);
  assert.deepEqual(store.searchArchive('chat', marker), []);
  const ctx = store.buildContext({ key: 'chat', uid: 'u' });
  clean(JSON.stringify(ctx.recent));
  assert.equal((await store.closeEpisode('chat')).closed, true);
  const current = store.chatStore.chats.get('chat');
  clean(current.summary.text);
  clean(JSON.stringify(readTimeline(current.dir)));
  clean(JSON.stringify(readSubjects(store.memoryDir, 'u')));
  assert.match(current.summary.text, /好啊/);
  assert.equal(current.summary.coveredThroughSeq, 3);
});
