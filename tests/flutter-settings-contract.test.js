'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { DEFAULT_CONFIG } = require('../src/infra/config');
const exampleConfig = require('../config/config.example.json');
const schema = require('../launcher_flutter/assets/config/windows-settings.json');

const fields = schema.groups.flatMap(group => group.fields);
const byPath = new Map(fields.map(field => [field.path, field]));

test('the Flutter asset defines unique fields, supported controls and valid numeric bounds', () => {
  assert.equal(schema.schema, 'whale-girl/windows-settings/v1');
  assert.equal(new Set(schema.groups.map(group => group.id)).size, schema.groups.length);
  assert.equal(byPath.size, fields.length);
  const controlKinds = ['text', 'multiline', 'secret', 'num', 'bool', 'select', 'selectnum',
    'slider', 'sliderInput', 'multiselect', 'color', 'file'];
  for (const field of fields) {
    assert.ok(field.path && field.label, field.path);
    assert.ok(controlKinds.includes(field.kind), `${field.path}: ${field.kind}`);
    assert.ok(Array.isArray(field.options), field.path);
    if (field.min != null && field.max != null) {
      assert.ok(field.min <= field.max, field.path);
    }
  }
});

test('kernel-bound fields use real configuration paths and the matching patch/read shape', () => {
  for (const field of fields.filter(item => item.interface.kind === 'config-patch')) {
    const read = config => field.path.split('.').reduce((parent, key) => parent?.[key], config);
    assert.notEqual(read(DEFAULT_CONFIG) ?? read(exampleConfig), undefined, field.path);
    assert.equal(field.interface.endpoint, '/api/config', field.path);
    assert.equal(field.interface.requestPath, `patch.${field.path}`);
    assert.equal(field.interface.readPath, `config.${field.path}`);
  }
});

test('service settings and launcher appearance keep their separate persistence contracts', () => {
  for (const key of ['provider', 'baseUrl', 'model', 'thinking', 'apiKey',
    'visionProvider', 'visionBaseUrl', 'visionModel', 'visionApiKey']) {
    assert.equal(byPath.get(key).interface.endpoint, '/api/settings');
    assert.equal(byPath.get(key).interface.requestPath, key);
  }
  assert.equal(byPath.get('provider').optionsSource, '/api/settings.providers');
  assert.equal(byPath.get('apiKey').interface.blankMeansUnchanged, true);
  assert.equal(byPath.get('visionApiKey').interface.blankMeansUnchanged, true);
  assert.equal(byPath.get('visionApiKey').interface.readPath, 'vision.keyMasked');
  assert.equal(byPath.get('visionModel').interface.readPath, 'vision.model');
  assert.equal(byPath.get('voice.apiKey').interface.clear.endpoint, '/api/config/clear-secrets');
  assert.equal(byPath.get('admin.spell').interface.clear.value, '');

  for (const field of schema.groups.find(group => group.id === 'appearance').fields) {
    assert.equal(field.interface.kind, 'launcher-json', field.path);
    assert.equal(field.interface.file, 'data/launcher-ui.json', field.path);
  }
  assert.deepEqual(byPath.get('backdropFit').options.map(option => option.value),
    ['fill', 'stretch', 'uniform']);
});
