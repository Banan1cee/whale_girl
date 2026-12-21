'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const registry = require('../src/services/pluginProtocolRegistry.json');

test('1-4 级协议矩阵没有孤立 provider，主题独立于等级', () => {
  assert.deepEqual(Object.keys(registry.levels).sort(), ['1', '2', '3', '4']);
  const covered = new Set();

  for (const levelName of Object.keys(registry.levels).sort()) {
    const level = registry.levels[levelName];
    assert.ok(Array.isArray(level.providers), levelName + ' providers');
    assert.equal(new Set(level.providers).size, level.providers.length, levelName + ' duplicate provider');
    if (['1', '2', '3'].includes(levelName)) assert.deepEqual(level.calls, []);

    for (const provider of level.providers) {
      assert.ok(Object.hasOwn(registry.providers, provider), `${levelName}: missing provider ${provider}`);
      const rule = registry.providers[provider];
      assert.ok(Array.isArray(rule.modes) && rule.modes.length > 0, provider + ' modes');
      assert.ok(Array.isArray(rule.scopes) && rule.scopes.length > 0, provider + ' scopes');
      assert.ok(rule.inputSchema && rule.outputSchema, provider + ' schemas');
      covered.add(provider);
    }

    for (const call of level.calls) {
      assert.ok(Object.hasOwn(registry.calls, call), `${levelName}: missing call ${call}`);
    }
  }

  assert.deepEqual([...covered].sort(), Object.keys(registry.providers).sort(),
    'every provider must be reachable from at least one level');
  const agentLevels = Object.entries(registry.levels)
    .filter(([, level]) => level.providers.includes(registry.agentTools.capability))
    .map(([name]) => Number(name)).sort();
  assert.deepEqual(agentLevels, registry.agentTools.levels.slice().sort());
  assert.deepEqual(registry.themes.providers, []);
  assert.deepEqual(registry.themes.calls, []);
  assert.deepEqual(registry.themes.dataAccess, []);
});

test('theme package policy describes the single Schema 1 layout contract', () => {
  const policy = registry.themes.packageSchema;
  assert.equal(policy.version, 1);
  assert.deepEqual(policy.requiredFields, ['schema', 'id', 'name']);
  assert.ok(policy.optionalFields.includes('permissions'));
  assert.ok(policy.optionalFields.includes('settings'));
  assert.ok(policy.optionalFields.includes('ui'));
  assert.ok(policy.optionalFields.includes('preview'));
  assert.ok(policy.permissions.includes('reminders.read'));
  assert.ok(policy.permissions.includes('reminders.write'));
  for (const permission of ['stickers.read', 'stickers.write', 'diagnostics.read', 'plugins.read', 'voice.read', 'voice.write', 'moments.read', 'moments.write', 'moments.content.read', 'persona.content.read', 'persona.content.write', 'persona.presets.read', 'persona.presets.write', 'bridge.read', 'bridge.control', 'reminders.settings.read', 'reminders.settings.write']) {
    assert.ok(policy.permissions.includes(permission), permission);
  }
  assert.equal(registry.themes.minAppVersion, '4.5.0');
  assert.deepEqual(policy.typeValues, ['light', 'partial', 'full']);
  assert.deepEqual(policy.platforms, ['windows', 'linux', 'macos']);
  assert.deepEqual(policy.fullLayout, {
    fields: ['layout', 'engine', 'entry', 'script', 'fallback', 'assets'],
    layout: 'full',
    engine: 'html',
    fallback: 'native',
    minAppVersion: '4.9.0',
    entryExtension: '.html',
    scriptExtension: '.js',
    maxAssets: 50,
  });
  assert.equal(policy.settings.maxItems, 50);
  assert.deepEqual(policy.settings.types, ['boolean', 'number']);
});
