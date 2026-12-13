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
