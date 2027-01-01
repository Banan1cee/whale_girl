'use strict';

// Keep the synchronous launcher parser usable offline, including local ZIPs.
const fs = require('node:fs');
const path = require('node:path');
const registry = require('../src/services/pluginProtocolRegistry.json');

const target = path.join(__dirname, '../launcher_flutter/lib/data/plugins/plugin_permissions.g.dart');
const literal = value => "'" + JSON.stringify(value).slice(1, -1)
  .replaceAll("'", "\\'").replaceAll('$', '\\$') + "'";
const names = values => ' <String>{' + values.map(literal).join(', ') + '}';
function render() {
  const { levels, calls, providers, limits } = registry;
  const declared = [...new Set(Object.values(levels).flatMap(rule => rule.calls))];
  const lines = [
    '// Generated from pluginProtocolRegistry.json by node scripts/generate-plugin-permissions.js.',
    '// dart format off',
    "part of 'plugin_market_service.dart';", '',
    'const _pluginMinTimeout = ' + limits.minExecutionTimeoutMs + ';',
    'const _pluginMaxTimeout = ' + limits.maxExecutionTimeoutMs + ';',
    'const pluginDisabledCalls =' + names(declared.filter(key => calls[key].enabled === false)) + ';',
    'const pluginIndependentlyApprovedCalls =' + names(declared.filter(key => calls[key].independentApproval)) + ';',
    'const pluginDeprecatedCalls = <String, String>{',
    ...declared.filter(key => calls[key].deprecated).map(key =>
      '  ' + literal(key) + ': ' + literal(calls[key].replacement) + ','),
    '};',
    'const _chatDataProviders =' + names(Object.keys(providers).filter(key =>
      key.startsWith('chat.') && providers[key].dataAccess?.length)) + ';', '',
  ];
  for (const key of ['providers', 'calls', 'dataAccess']) {
    lines.push('const _' + key + 'ByLevel = <int, Set<String>>{');
    for (const [level, rule] of Object.entries(levels)) {
      const values = rule[key] || [];
      if (new Set(values).size !== values.length) throw new Error('duplicate ' + key + ' at level ' + level);
      lines.push('  ' + level + ': <String>{' + (values.length
        ? '\n' + values.map(name => '    ' + literal(name) + ',').join('\n') + '\n  ' : '') + '},');
    }
    lines.push('};', '');
  }
  lines.push('const _providerRules = <String, ({Set<String> modes, Set<String> scopes,',
    '    (int, int)? interval, (int, int)? priority})>{');
  for (const [key, { modes, scopes, intervalSeconds: interval, priority }] of Object.entries(providers)) {
    lines.push('  ' + literal(key) + ': (',
      '    modes:' + names(modes) + ', scopes:' + names(scopes) + ',',
      '    interval: ' + (interval ? '(' + interval.min + ', ' + interval.max + ')' : 'null') + ',',
      '    priority: ' + (priority ? '(' + priority.minimum + ', ' + priority.maximum + ')' : 'null') + ',',
      '  ),');
  }
  return lines.concat('};', '').join('\n');
}
if (require.main === module) {
  const output = render();
  if (process.argv.includes('--check')) {
    if (fs.readFileSync(target, 'utf8').replaceAll('\r\n', '\n') !== output) {
      throw new Error('Launcher plugin permissions are stale. Run node scripts/generate-plugin-permissions.js');
    }
  } else {
    fs.writeFileSync(target, output);
  }
}
module.exports = { render, target };
