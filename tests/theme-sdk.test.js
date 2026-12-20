'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname,
  '../launcher_flutter/lib/data/theme/theme_sdk.dart'), 'utf8').split("r'''")[1].split("''';")[0];

async function main() {
  let onReady;
  let timeout;
  const requests = [];
  const events = new Map();
  const window = {addEventListener: (name, listener) => {
    events.set(name, listener);
    if (name === 'flutterInAppWebViewPlatformReady') onReady = listener;
  }};
  const context = vm.createContext({window,
    setTimeout: callback => { timeout = callback; return 1; }, clearTimeout() {}});
  vm.runInContext(source, context);
  const pending = window.whale.runtime.getStatus();
  assert.equal(requests.length, 0);
  window.flutter_inappwebview = {callHandler: async (handler, request) => {
    requests.push({handler, request});
    return {ok: true, result: {running: true}};
  }};
  onReady();
  assert.equal((await pending).running, true);
  assert.equal(requests[0].handler, 'whaleTheme');
  assert.equal(requests[0].request.method, 'runtime.getStatus');
  await window.whale.navigation.openNative('settings');
  assert.equal(requests[1].request.params.page, 'settings');
  window.flutter_inappwebview.callHandler = async () => ({ok: false,
    error: {code: 'THEME_INACTIVE'}});
  await assert.rejects(window.whale.app.getInfo(), {code: 'THEME_INACTIVE'});
  assert.equal(Object.isFrozen(window.whale), true);
  let changes = 0;
  const unsubscribe = window.whale.events.on('runtime.changed', status => {
    assert.equal(status.running, true);
    assert.equal(Object.isFrozen(status), true);
    changes++;
  });
  window.whale.events.on('runtime.changed', () => { throw new Error('theme bug'); });
  let secondChanges = 0;
  const second = () => { secondChanges++; };
  window.whale.events.on('runtime.changed', second);
  events.get('whale:runtime.changed')({detail: {running: true}});
  assert.equal(changes, 1);
  assert.equal(secondChanges, 1);
  unsubscribe();
  window.whale.events.off('runtime.changed', second);
  events.get('whale:runtime.changed')({detail: {running: true}});
  assert.equal(changes, 1);
  assert.equal(secondChanges, 1);
  assert.throws(() => window.whale.events.on('settings.changed', () => {}),
    {code: 'INVALID_EVENT'});

  const delayedWindow = {addEventListener: (name, callback) => {
    if (name === 'flutterInAppWebViewPlatformReady') onReady = callback;
  }};
  vm.runInContext(source, vm.createContext({window: delayedWindow,
    setTimeout: callback => { timeout = callback; return 1; }, clearTimeout() {}}));
  const timedOut = delayedWindow.whale.ready();
  timeout();
  await assert.rejects(timedOut, {code: 'THEME_TIMEOUT'});
  let lateCalls = 0;
  delayedWindow.flutter_inappwebview = {callHandler: () => { lateCalls++; }};
  onReady();
  await Promise.resolve();
  assert.equal(lateCalls, 0);
  console.log('Theme SDK tests passed');
}
main().catch(error => { console.error(error); process.exitCode = 1; });
