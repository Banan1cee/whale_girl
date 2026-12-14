'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

test('migration selectors send supported Docker routes for Windows and browser sources', async () => {
  const source = fs.readFileSync(path.join(__dirname, '../tools/remote-console/public/app.js'), 'utf8');
  const panelSource = source.slice(source.indexOf('function systemPanel('), source.indexOf('\nasync function loadPageSummary('));
  const controls = new Map();
  const buttons = new Map();
  const requests = [];
  class Element {
    constructor() { this.options = []; this._value = ''; }
    append(...items) { this.options.push(...items); }
    set value(value) { this._value = this.options.some(item => item.value === value) ? value : ''; }
    get value() { return this._value; }
  }
  const context = vm.createContext({
    document: { createElement: () => new Element() },
    Option: function Option(label, value) { this.label = label; this.value = value; },
    featureInput: () => ({ value: '/data/backups/fixture.tar.gz' }),
    featureField: (_parent, label, control) => controls.set(label, control),
    featureButton: (label, action) => { buttons.set(label, action); return new Element(); },
    run: action => action(), notice() {},
    runPageCommand: async (action, _value, body) => {
      requests.push({ action, ...body });
      return { route: { source: body.source, target: body.target } };
    },
  });
  vm.runInContext(panelSource, context);
  context.systemPanel({});
  assert.equal(controls.get('迁移目标').value, 'docker');
  await buttons.get('预检迁移')();
  assert.equal(requests[0].source, 'windows');
  assert.equal(requests[0].target, 'docker');
  controls.get('迁移源').value = 'docker-browser';
  await buttons.get('预检迁移')();
  assert.equal(requests[1].target, 'docker-headless');
});
