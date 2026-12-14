'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { consoleListenHost } = require('../tools/remote-console/server');

test('Docker listener requires explicit wildcard binding', () => {
  assert.equal(consoleListenHost(''), '127.0.0.1');
  assert.equal(consoleListenHost('0.0.0.0'), '0.0.0.0');
  assert.equal(consoleListenHost('::'), '127.0.0.1');
});

test('QR results stay attached and use a disposable CSP-compatible image', async () => {
  const app = fs.readFileSync(path.join(__dirname, '../tools/remote-console/public/app.js'), 'utf8');
  const command = app.slice(app.indexOf('async function runPageCommand('), app.indexOf('\nfunction featureButton('));
  let refreshes = 0;
  const result = { mime: 'image/png', data: 'fixture' };
  const context = vm.createContext({
    token: 'fixture', selectedPage: 'account', request: async () => result,
    loadPageSummary: async () => { refreshes += 1; }, notice() {},
  });
  vm.runInContext(command, context);
  assert.equal(await context.runPageCommand('login-qr'), result);
  assert.equal(refreshes, 0);
  const panel = app.slice(app.indexOf('function loginPanel('), app.indexOf('function loginPanel(') + 3000);
  assert.match(panel, /URL\.createObjectURL\(new Blob/);
  assert.match(panel, /URL\.revokeObjectURL/);
  assert.doesNotMatch(panel, /data:image/);
});
