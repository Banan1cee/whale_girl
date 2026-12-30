'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { startServer } = require('../server');
const presets = require('../src/persona/presets');
const { saveLocalConfiguration, readSnapshot } = require('../src/services/launcherSnapshot');

async function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-portable-'));
  fs.writeFileSync(path.join(root, 'config.json'), JSON.stringify({
    watchConfig: false, env: { autoDetect: false }, features: { memorySnapshot: false },
    persona: { master: { names: ['private-owner'], wxids: ['wxid_test_owner'] } },
  }));
  const app = await startServer({ root, env: { WHALE_LOG_FILE: '' }, port: 0 });
  t.after(async () => { await app.close(); fs.rmSync(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 }); });
  return { ...app, root };
}

async function post(app, route, body) {
  const response = await fetch(app.url + route, { method: 'POST', headers: { 'content-type': 'application/json',
    ...(route === '/api/care/sent' ? { 'x-bot-token': app.runtime.gateways.get('wechat').options.inboundToken, 'x-whale-bridge': '1' } : {}) }, body: JSON.stringify(body) });
  const result = await response.json();
  assert.equal(result.ok, true, result.error);
  return result;
}

const fields = {
  name: '小鱼', age: 31, job: '画家', appearance: '', personality: '沉静',
  background: '', customPrompt: '', ownerName: '老大', aliases: ['小鱼儿'],
  masterRoast: true, proactive: false, opinions: false, emoji: '少', emojiChance: 0.8,
  privateMaxChars: 188, groupMaxChars: 88, historyTurns: 350, groupHistoryTurns: 250,
  maxBubbles: 4,
};

test('单文件完整保存表达设置，导出白名单不包含账号与运行配置', async t => {
  const app = await fixture(t);
  await post(app, '/api/persona', fields);
  const result = await post(app, '/api/persona/preset/save', { name: '安静的小鱼' });
  const file = path.join(app.root, 'data/personas', result.preset.id + '.json');
  const saved = JSON.parse(fs.readFileSync(file, 'utf8'));
  assert.equal(saved.personaName, fields.name);
  for (const key of Object.keys(fields).filter(k => k !== 'name')) assert.deepEqual(saved[key], fields[key], key);
  const exported = (await post(app, '/api/persona/export', {})).persona;
  assert.equal(exported.schemaVersion, 1);
  assert.deepEqual(presets.toPatch(exported), fields);
  assert.doesNotMatch(JSON.stringify(exported), /private-owner|wxid_test_owner|apiKey|permissions|mutedGroups/);
});

test('主人资料在线离线成对保存，联系人自定义微信号只在详细读取中返回', async t => {
  const app = await fixture(t);
  const entries = [
    { name: '联系人甲', wxid: 'wxid_test_owner', wechatId: 'example_account_a' },
    { name: '联系人乙', wxid: 'wxid_test_other', wechatId: '' },
  ];
  const accountPatch = rows => ({
    'persona.master.names': rows.map(row => row.name),
    'persona.master.wxids': rows.map(row => row.wxid),
    'persona.master.ownerContacts': { entries: rows },
  });
  await post(app, '/api/config', { patch: accountPatch(entries) });
  assert.deepEqual(readSnapshot(app.root, {})['/api/config'].config.persona.master.ownerContacts.entries, entries);

  app.runtime.contacts.sync({ items: entries });
  const simple = await (await fetch(app.url + '/api/wechat/contacts')).json();
  const detailed = await (await fetch(app.url + '/api/wechat/contacts?includeWechatId=1')).json();
  assert.equal(simple.items[0].wechatId, undefined);
  assert.equal(detailed.items[0].wechatId, entries[0].wechatId);
  assert.equal(detailed.items[1].wechatId, undefined);
  const exported = (await post(app, '/api/persona/export', {})).persona;
  assert.doesNotMatch(JSON.stringify(exported), /wechatId|ownerContacts|example_account_a/);

  const local = await saveLocalConfiguration(app.root, { path: '/api/config', body: { patch: accountPatch(entries.slice(1)) } }, {});
  assert.deepEqual(local.config.persona.master.wxids, [entries[1].wxid]);
  assert.deepEqual(local.config.persona.master.ownerContacts.entries, entries.slice(1));
});

test('私聊群聊均可保存 4000 字，导出、预设和离线读取不缩回旧上限', async t => {
  const app = await fixture(t);
  const limits = { privateMaxChars: 4000, groupMaxChars: 4000 };
  const check = persona => {
    for (const [key, value] of Object.entries(limits)) assert.equal(persona[key], value, key);
  };
  check((await post(app, '/api/persona', limits)).persona);
  check(presets.toPatch((await post(app, '/api/persona/export', {})).persona));
  check(presets.toPatch({ privateMaxChars: '4000', groupMaxChars: '4001' }));
  const body = { privateMaxChars: 4001, groupMaxChars: 5000 };
  await saveLocalConfiguration(app.root, { path: '/api/persona', body }, {});
  check(readSnapshot(app.root, {})['/api/persona'].persona);
});
