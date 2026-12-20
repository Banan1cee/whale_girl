'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

async function main() {
  const root = path.join(__dirname, '../launcher_flutter/examples/html-full-theme');
  const theme = JSON.parse(fs.readFileSync(path.join(root, 'theme.json'), 'utf8'));
  const html = fs.readFileSync(path.join(root, theme.ui.entry), 'utf8');
  const listeners = new Map();
  const nodes = new Map();
  for (const selector of ['#runtime-label', '#app-version', '.pill', '#open-settings']) {
    nodes.set(selector, {textContent: '', classList: {toggle() {}},
      addEventListener: (event, callback) => {
        const key = `${selector}:${event}`;
        listeners.set(key, [...(listeners.get(key) || []), callback]);
      }});
  }
  let readyCalls = 0;
  let subscriptions = 0;
  const navigations = [];
  let runtimeListener;
  const context = vm.createContext({document: {querySelector: selector => nodes.get(selector)},
    whale: {
      ready: async () => { readyCalls++; return {version: '4.9.0', sdkVersion: '1.0.0'}; },
      runtime: {getStatus: async () => ({running: false, ready: false})},
      events: {on: (event, listener) => {
        assert.equal(event, 'runtime.changed');
        subscriptions++;
        runtimeListener = listener;
      }},
      navigation: {openNative: async page => navigations.push(page)},
    }});
  // 模拟浏览器先执行页面脚本，宿主在加载完成后再执行清单脚本。
  for (const match of html.matchAll(/<script\b[^>]*src=["']([^"']+)["'][^>]*><\/script>/gi)) {
    vm.runInContext(fs.readFileSync(path.join(root, path.dirname(theme.ui.entry), match[1]), 'utf8'), context);
  }
  if (theme.ui.script) {
    vm.runInContext(fs.readFileSync(path.join(root, theme.ui.script), 'utf8'), context);
  }
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(readyCalls, 1, '示例只能初始化一次');
  assert.equal(subscriptions, 1, '运行状态只能订阅一次');
  assert.match(nodes.get('#app-version').textContent, /4\.9\.0/);
  assert.equal(nodes.get('#runtime-label').textContent, '鲸鲸内核未启动');
  runtimeListener({running: true, ready: true});
  assert.equal(nodes.get('#runtime-label').textContent, '鲸鲸内核运行中');
  const clicks = listeners.get('#open-settings:click');
  assert.equal(clicks.length, 1);
  await clicks[0]();
  assert.deepEqual(navigations, ['settings']);
  console.log('Theme example tests passed');
}
main().catch(error => { console.error(error); process.exitCode = 1; });
