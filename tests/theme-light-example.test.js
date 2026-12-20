'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const {validate, zip} = require('../scripts/theme-dev');

async function main() {
  const root = path.join(__dirname, '../launcher_flutter/examples/html-light-theme');
  const bundle = validate(root);
  assert.equal(bundle.files.size, 5);
  assert.ok(zip(bundle.files).length > 0);
  const nodes = new Map();
  for (const id of ['running', 'ready', 'bridge', 'wechat', 'busy', 'uptime', 'notice', 'version']) {
    nodes.set(`#${id}`, {textContent: '', classList: {add() {}, toggle() {}}});
  }
  const pages = ['status', 'persona', 'reminders', 'bridge', 'settings', 'stickers', 'voice', 'moments', 'diagnostics', 'plugins'];
  const buttons = pages.map(page => ({dataset: {page}, addEventListener(event, callback) {
    assert.equal(event, 'click'); this.click = callback;
  }}));
  let runtimeListener;
  let readyCalls = 0;
  let subscriptions = 0;
  const navigations = [];
  const context = vm.createContext({document: {querySelector: key => nodes.get(key), querySelectorAll: () => buttons}, whale: {
    ready: async () => ({version: '4.9.0', sdkVersion: '1.0.0'}),
    runtime: {getStatus: async () => ({running: false, uptimeSeconds: 5})},
    events: {on: (event, callback) => {assert.equal(event, 'runtime.changed'); subscriptions++; runtimeListener = callback;}},
    theme: {ready: async () => {
      assert.match(nodes.get('#version').textContent, /4.9.0/);
      assert.equal(nodes.get('#running').textContent, '未启动');
      assert.equal(subscriptions, 1);
      readyCalls++;
    }},
    navigation: {openNative: async page => navigations.push(page)},
  }});
  vm.runInContext(fs.readFileSync(path.join(root, bundle.theme.ui.script), 'utf8'), context);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(readyCalls, 1);
  runtimeListener({running: true, ready: true, uptimeSeconds: 32});
  assert.equal(nodes.get('#running').textContent, '运行中');
  assert.equal(nodes.get('#uptime').textContent, '32 秒');
  for (const button of buttons) {await button.click(); assert.equal(button.disabled, false);}
  assert.deepEqual(navigations, pages);
  console.log('Light HTML theme tests passed');
}
main().catch(error => {console.error(error); process.exitCode = 1;});
