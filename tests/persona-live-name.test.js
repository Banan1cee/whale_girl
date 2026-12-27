'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { startServer } = require('../server');
const persona = require('../src/persona');

async function boot(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-live-name-'));
  fs.writeFileSync(path.join(root, 'config.json'), JSON.stringify({
    env: { autoDetect: false }, features: { memorySnapshot: false },
  }));
  const app = await startServer({ root, env: { WHALE_LOG_FILE: '' }, port: 0 });
  t.after(async () => { await app.close(); fs.rmSync(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 40 }); });
  return { ...app, root };
}

async function post(app, route, body) {
  const response = await fetch(app.url + route, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) });
  const result = await response.json();
  assert.equal(response.status, 200, result.error);
  assert.equal(result.ok, true, result.error);
  return result;
}

test('自定义主人称呼不授予陌生人身份', async (t) => {
  const app = await boot(t);
  await post(app, '/api/persona', { name: '小鱼', customPrompt: '你叫鲸鲸，称呼主人为主人。' });
  await post(app, '/api/settings', { userName: '老大' });
  const make = (isMaster) => persona.buildPromptParts({ config: app.runtime.config,
    msg: { chatType: 'private', senderName: '测试成员', isMaster, text: '你叫什么' }, profile: {}, now: new Date() });
  assert.match(make(false).system, /当前发言者不是主人|没有命令权/);
});
