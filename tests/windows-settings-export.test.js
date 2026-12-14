'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const {
  EXPECTED,
  RESOURCE_FILE,
  buildWindowsSettings,
  parseFieldSpecs,
  renderJson,
} = require('../scripts/export-windows-settings');

const root = path.resolve(__dirname, '..');
const resourcePath = path.join(root, RESOURCE_FILE);
const resourceText = fs.readFileSync(resourcePath, 'utf8');
const resource = JSON.parse(resourceText);
const fields = resource.groups.flatMap((group) => group.fields);
const byPath = new Map(fields.map((field) => [field.path, field]));

test('windows-settings.json is deterministic and generated from the current launcher source', () => {
  const generated = buildWindowsSettings();
  assert.equal(resourceText, renderJson(generated));
  assert.deepEqual(resource, generated);
});

test('numeric inputs accept the same range as config patches', () => {
  const { FIELDS } = require('../src/infra/configSchema');
  for (const field of fields) {
    const rule = FIELDS[field.path];
    if (field.kind !== 'num' || !rule) continue;
    assert.deepEqual([field.inputMin ?? field.min, field.inputMax ?? field.max],
      [rule.min, rule.max], field.path);
  }
});

test('the exporter counts every FieldSpec and never silently drops one', () => {
  assert.equal(resource.coverage.fieldSpecTotal, EXPECTED.fieldSpec);
  assert.equal(resource.coverage.fieldSpecStatic, EXPECTED.staticFieldSpec);
  assert.equal(resource.coverage.fieldSpecDynamic, EXPECTED.dynamicFieldSpec);
  assert.equal(resource.coverage.sourceFieldSpecMissing, 0);
  assert.equal(fields.filter((field) => field.fieldSpecBacked).length, EXPECTED.fieldSpec);
  assert.equal(new Set(fields.map((field) => field.path)).size, fields.length);
});

test('every resource field has the keys the Flutter settings form needs', () => {
  const required = ['path', 'label', 'kind', 'hint', 'min', 'max', 'step', 'options', 'interface'];
  for (const field of fields) {
    for (const key of required) {
      assert.ok(Object.hasOwn(field, key), `${field.path} is missing ${key}`);
    }
    assert.equal(typeof field.path, 'string');
    assert.equal(typeof field.label, 'string');
    assert.equal(typeof field.kind, 'string');
    assert.equal(typeof field.hint, 'string');
    assert.ok(Array.isArray(field.options), `${field.path}.options must be an array`);
  }
  assert.equal(fields.length, resource.coverage.fieldTotal);
  assert.equal(resource.groups.length, resource.coverage.groups);
});

test('config fields and /api/settings fields are attributed to the real endpoints', () => {
  assert.deepEqual(byPath.get('group.freeChatChance').interface, {
    kind: 'config-patch',
    method: 'POST',
    endpoint: '/api/config',
    path: 'group.freeChatChance',
    requestPath: 'patch.group.freeChatChance',
    readPath: 'config.group.freeChatChance',
  });
  assert.equal(byPath.get('deepseek.temperature').interface.kind, 'config-patch');
  assert.equal(byPath.get('voice.timeoutMs').interface.kind, 'config-patch');
  assert.equal(byPath.get('websearch.zhihu.dailyLimit').interface.kind, 'config-patch');
  assert.equal(byPath.get('vision.timeoutMs').interface.kind, 'config-patch');

  const provider = byPath.get('provider');
  assert.equal(provider.interface.kind, 'settings');
  assert.equal(provider.interface.endpoint, '/api/settings');
  assert.equal(provider.interface.requestPath, 'provider');
  assert.equal(provider.optionsSource, '/api/settings.providers');

  assert.equal(byPath.get('apiKey').interface.kind, 'settings');
  assert.equal(byPath.get('apiKey').interface.blankMeansUnchanged, true);
  assert.equal(byPath.get('thinking').interface.kind, 'settings');
  assert.equal(byPath.get('thinking').valueType, 'boolean');
  assert.equal(byPath.get('visionModel').interface.kind, 'settings');
  assert.equal(byPath.get('visionModel').interface.readPath, 'vision.model');
  assert.equal(byPath.get('visionModel').interface.statusProjection, true);
  assert.equal(byPath.get('visionApiKey').interface.readPath, 'vision.keyMasked');
});

test('model, thinking, vision, voice, search and admin dynamic fields are complete', () => {
  const expectedPaths = [
    'provider',
    'baseUrl',
    'model',
    'apiKey',
    'thinking',
    'visionProvider',
    'visionBaseUrl',
    'visionModel',
    'visionApiKey',
    'voice.enabled',
    'voice.provider',
    'websearch.api.enabled',
    'websearch.api.followChat',
    'websearch.api.providers',
    'admin.spell',
    'group.requireAt',
    'group.freeChat',
    'theme',
    'backdrop',
    'backdropFit',
    'backdropBlur',
    'backdropOpacity',
    'surfaceOpacity',
    'monet',
    'accentColor',
    'tintColor',
    'textColor',
    'textHalo',
  ];
  for (const fieldPath of expectedPaths) {
    assert.ok(byPath.has(fieldPath), `missing dynamic field ${fieldPath}`);
  }
  assert.equal(fields.filter((field) => !field.fieldSpecBacked).length, expectedPaths.length);

  assert.deepEqual(
    byPath.get('voice.provider').options.map((option) => option.value),
    ['follow', 'auto', 'deepseek', 'dashscope', 'custom']
  );
  assert.equal(byPath.get('websearch.api.providers').kind, 'multiselect');
  assert.equal(byPath.get('websearch.api.providers').multiple, true);
  assert.deepEqual(
    byPath.get('websearch.api.providers').options.map((option) => option.value),
    ['deepseek', 'zhihu']
  );
  assert.equal(byPath.get('admin.spell').interface.clear.endpoint, '/api/config');
  assert.equal(byPath.get('admin.spell').interface.clear.value, '');
  assert.equal(byPath.get('voice.apiKey').interface.clear.endpoint, '/api/config/clear-secrets');
});

test('appearance fields point to launcher-ui.json instead of bot config', () => {
  for (const fieldPath of ['theme', 'backdrop', 'backdropBlur', 'accentColor', 'textHalo']) {
    const field = byPath.get(fieldPath);
    assert.equal(field.interface.kind, 'launcher-json');
    assert.equal(field.interface.file, 'data/launcher-ui.json');
  }
  const backdropOpacity = byPath.get('backdropOpacity');
  assert.deepEqual(backdropOpacity.visibleWhen, {
    transform: 'storageOpacity = 1 - uiPercent / 100',
    storageMin: 0,
    storageMax: 1,
  });
  assert.deepEqual(
    byPath.get('backdropFit').options.map((option) => option.value),
    ['fill', 'stretch', 'uniform']
  );
});

test('batch request profiles preserve Win form semantics', () => {
  const profiles = new Map(resource.requestProfiles.map((profile) => [profile.id, profile]));
  const chat = profiles.get('chat.save');
  assert.equal(chat.endpoint, '/api/settings');
  assert.deepEqual(chat.always, { mock: false });
  assert.ok(chat.fields.includes('provider'));
  assert.ok(chat.fields.includes('thinking'));
  assert.deepEqual(chat.blankMeansUnchanged, ['apiKey']);

  const vision = profiles.get('vision.save');
  assert.equal(vision.endpoint, '/api/settings');
  assert.deepEqual(vision.blankMeansUnchanged, ['visionApiKey']);

  const voicePreset = profiles.get('voice.providerPreset');
  assert.equal(voicePreset.presets[0].patch['voice.model'], '');
  assert.equal(voicePreset.presets[1].patch['voice.model'], 'qwen3-asr-flash');

  const search = profiles.get('search.apiToggle');
  assert.deepEqual(search.whenDisabled['websearch.api.providers'], []);
  assert.deepEqual(search.whenDisabled.clearSecrets, [
    'websearch.deepseek.apiKey',
    'websearch.zhihu.accessSecret',
  ]);
  assert.deepEqual(profiles.get('voice.disable').whenDisabled.clearSecrets, ['voice.apiKey']);
});

test('special Win-only settings are explicitly listed instead of invented as config paths', () => {
  const ids = resource.specialUi.map((item) => item.id);
  assert.ok(ids.includes('theme.current'));
  assert.ok(ids.includes('page.style'));
  assert.ok(ids.includes('legacy.memory'));
  assert.ok(ids.includes('search.policy'));
  assert.equal(resource.coverage.sourceFieldSpecMissing, 0);
});

test('the lightweight C# parser ignores strings/comments and handles arrays and signed numbers', () => {
  const fixture = [
    'class Fixture {',
    '  private static List<SectionSpec> Specs() => new List<SectionSpec>',
    '  {',
    '    new SectionSpec { Title = "测试", Fields =',
    '    {',
    '      new FieldSpec { Path = "static.path", Label = "静态", Kind = "select", Options = new[] { "a", "b" } }',
    '    }},',
    '  };',
    '  void Later() {',
    '    var decoy = "{ Path = \\"fake.path\\", Label = \\"假\\" }";',
    '    // new FieldSpec { Path = "comment.path", Label = "假" }',
    '    new FieldSpec { Path = "dynamic.path", Label = "动态", Kind = "num", Min = -1.5, Max = 2, IsInt = false };',
    '  }',
    '}',
  ].join('\n');

  const parsed = parseFieldSpecs(fixture);
  assert.deepEqual(parsed.specs.map((field) => field.path), ['static.path', 'dynamic.path']);
  assert.deepEqual(parsed.specs[0].options, ['a', 'b']);
  assert.equal(parsed.specs[1].min, -1.5);
  assert.equal(parsed.specs[1].isInteger, false);
  assert.equal(parsed.specs[0].scope, 'static');
  assert.equal(parsed.specs[1].scope, 'dynamic');
});

test('resource remains compact enough for the bundled Flutter asset and ships source hashes', () => {
  assert.ok(Buffer.byteLength(resourceText) < 256 * 1024);
  assert.ok(resource.source.files.length >= 4);
  for (const file of resource.source.files) {
    assert.match(file.sha256, /^[0-9a-f]{64}$/);
    assert.ok(file.bytes > 0);
  }
});
