'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
async function main() {
  for (const name of ['html-full-theme', 'html-light-theme']) {
    const root = path.join(__dirname, '../launcher_flutter/examples', name);
    const source = fs.readFileSync(path.join(root, 'ui/app.js'), 'utf8');
    const html = fs.readFileSync(path.join(root, 'ui/index.html'), 'utf8');
    const nodes = new Map();
    function node() { return {value: '', children: [], disabled: false, textContent: '',
      replaceChildren(...items) {this.children = items;}, append(item) {this.children.push(item);},
      addEventListener() {}}; }
    for (const id of ['reminder-list', 'reminder-notice', 'reminder-chat', 'reminder-text', 'reminder-at', 'reminder-type', 'create-reminder', 'refresh-reminders']) {
      assert.ok(html.includes(`id="${id}"`), `${name}: missing ${id}`);
      nodes.set('#' + id, node());
    }
    let items = [{id: 'r1', chatId: 'test-chat', text: '<script>untrusted</script>', status: 'pending'}];
    const context = vm.createContext({document: {querySelector: id => nodes.get(id), createElement: node}, whale: {reminders: {
      list: async ({limit}) => {assert.equal(limit, 20); return items;},
    }}});
    vm.runInContext(source.slice(0, source.indexOf('const refreshThemeReminders')) + '\nglobalThis.refresh = setupThemeReminders();', context);
    await context.refresh();
    const row = nodes.get('#reminder-list').children[0];
    assert.match(row.children[0].textContent, /<script>untrusted<\/script>/, 'text must remain plain text');
    items = [];
    await context.refresh();
    assert.equal(nodes.get('#reminder-list').children.length, 0);
    assert.match(nodes.get('#reminder-notice').textContent, /暂无提醒/);
  }
  console.log('HTML theme reminder data and escaping checks passed');
}
main().catch(error => {console.error(error); process.exitCode = 1;});
