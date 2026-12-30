'use strict';

// Flutter integration probe. Reading the kernel snapshot runs no plugin entry.
const { UnifiedPluginRuntime } = require('../../src/services/unifiedPluginRuntime');
const { version, updateEpoch } = require('../../package.json');

async function main() {
  const [dataDir, id] = process.argv.slice(2);
  if (!dataDir || !id) throw new Error('expected an isolated data directory and plugin ID');
  const runtime = new UnifiedPluginRuntime({ dataDir, logger: null, appVersion: version, appEpoch: updateEpoch });
  try {
    const plugin = runtime.read(id);
    const result = plugin && {
      id: plugin.id, packageHash: plugin.packageHash, hooks: plugin.hooks, calls: plugin.calls,
      dataAccess: plugin.dataAccess, settings: plugin.settings,
    };
    process.stdout.write(JSON.stringify(result));
  } finally {
    await runtime.stop();
  }
}

main().catch(error => { console.error(error); process.exitCode = 1; });
