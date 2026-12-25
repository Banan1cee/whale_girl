'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { createConsole } = require('../tools/remote-console/server');

test('Linux voice page keeps the missing adapter explicit and rejects management commands', async t => {
  const actions = [];
  const token = 'a'.repeat(48);
  const server = createConsole({ token, linuxRuntime: true,
    controlLauncher: async action => { actions.push(action); throw new Error('unexpected Windows action'); } });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const response = await fetch(`http://127.0.0.1:${server.address().port}/console/page`, {
    method: 'POST', headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
    body: JSON.stringify({ page: 'voice' }),
  });
  assert.equal(response.status, 200);
  const result = await response.json();
  assert.equal(result.voice.available, false);
  assert.match(result.voice.reason, /winsdk|Windows/);
  assert.deepEqual(actions, []);
  for (const action of ['voice-toggle', 'voice-save', 'voice-test']) {
    const rejected = await fetch(`http://127.0.0.1:${server.address().port}/console/page-command`, {
      method: 'POST', headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
      body: JSON.stringify({ action, body: { enabled: true } }),
    });
    assert.equal(rejected.status, 409, action);
    assert.match((await rejected.json()).error, /Linux Web 语音/);
  }
  assert.deepEqual(actions, []);
});
