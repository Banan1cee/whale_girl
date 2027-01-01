'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const { createHash, randomUUID } = require('node:crypto');
const { selectTestPython } = require('./helpers/test-python');
const { UnifiedPluginRuntime } = require('../src/services/unifiedPluginRuntime');
const registry = require('../src/services/pluginProtocolRegistry.json');
const packageVersion = require('../package.json').version;

const ROOT = path.resolve(__dirname, '..');
const MANAGER = path.join(ROOT, 'linux', 'scripts', 'plugin-manager.js');
const MAX_OUTPUT = 32 * 1024 * 1024;
const TEST_PYTHON = selectTestPython() || (process.platform === 'win32' ? 'python' : 'python3');
const sha = value => createHash('sha256').update(value).digest('hex');

const MAKE_ZIP = String.raw`
import base64
import json
import sys
import zipfile

payload = json.loads(sys.stdin.read())
with zipfile.ZipFile(sys.argv[1], "w") as archive:
    for entry in payload["entries"]:
        info = zipfile.ZipInfo(entry["name"])
        info.compress_type = entry.get("compressType", zipfile.ZIP_DEFLATED)
        info.external_attr = int(entry.get("externalAttr", 0o600 << 16))
        archive.writestr(info, base64.b64decode(entry["data"]))
`;

function setup(t, { plugins = true, configMode = 'valid' } = {}) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-linux-plugin-manager-'));
  const configDir = path.join(root, 'config');
  const dataDir = path.join(root, 'data');
  const fixtures = path.join(root, 'fixtures');
  fs.mkdirSync(configDir, { recursive: true });
  fs.mkdirSync(dataDir, { recursive: true });
  fs.mkdirSync(fixtures, { recursive: true });
  if (configMode === 'valid') {
    fs.writeFileSync(path.join(configDir, 'config.json'), JSON.stringify({ features: { plugins } }));
  } else if (configMode === 'bad') {
    fs.writeFileSync(path.join(configDir, 'config.json'), '{"features":');
  }
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  return {
    root,
    configDir,
    dataDir,
    fixtures,
    pluginsDir: path.join(dataDir, 'plugins'),
    env: {
      ...process.env,
      WHALE_CONFIG_HOME: configDir,
      WHALE_DATA_HOME: dataDir,
      WHALE_PLUGIN_PYTHON: TEST_PYTHON,
    },
  };
}

function setPluginsEnabled(context, enabled) {
  fs.writeFileSync(path.join(context.configDir, 'config.json'), JSON.stringify({ features: { plugins: enabled } }));
}

function runManager(context, request, env = context.env) {
  const result = spawnSync(process.execPath, [MANAGER], {
    cwd: ROOT,
    env,
    input: JSON.stringify(request),
    encoding: 'utf8',
    timeout: 30000,
    maxBuffer: MAX_OUTPUT,
  });
  assert.ifError(result.error);
  assert.equal(result.status, 0, 'manager process must exit successfully');
  assert.equal(result.stderr, '', 'manager must not emit stderr');
  const output = result.stdout.trim();
  assert.ok(output, 'manager must emit one JSON response');
  assert.equal(output.split('\n').length, 1, 'manager must emit exactly one JSON line');
  return JSON.parse(output);
}

function ok(context, request) {
  const response = runManager(context, request);
  assert.equal(response.ok, true, response.ok ? '' : response.error?.code);
  return response.result;
}

function rejected(context, request, code) {
  const response = runManager(context, request);
  assert.equal(response.ok, false, 'request should fail');
  if (code !== undefined) assert.equal(response.error.code, code);
  return response.error;
}

function zipEntry(name, data, options = {}) {
  return {
    name,
    data: Buffer.isBuffer(data) ? data.toString('base64') : Buffer.from(String(data)).toString('base64'),
    ...options,
  };
}

function makeZip(file, entries) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const result = spawnSync(TEST_PYTHON, ['-I', '-B', '-c', MAKE_ZIP, file], {
    input: JSON.stringify({ entries }),
    encoding: 'utf8',
    timeout: 15000,
  });
  assert.ifError(result.error);
  assert.equal(result.status, 0, result.stderr);
  return file;
}

function manifestFor({
  id,
  level = 4,
  name = 'Fixture Plugin',
  author = 'Fixture Author',
  version = '1.0.0',
  description = 'Fixture plugin',
  provides,
  calls = [],
  dataAccess,
  settingsSchema,
} = {}) {
  const policy = registry.levels[String(level)];
  const manifest = {
    format: registry.format,
    level,
    id,
    name,
    author,
    version,
    minAppVersion: packageVersion,
    description,
    entry: policy.entry,
    runtime: policy.runtime,
    provides: provides === undefined
      ? (level === 0 ? {} : { 'tool.run@1': { mode: 'tool', scope: 'manual' } })
      : provides,
    calls,
  };
  if (dataAccess !== undefined) manifest.dataAccess = dataAccess;
  if (settingsSchema !== undefined) manifest.settingsSchema = settingsSchema;
  return manifest;
}

function entryFor(level, source = "exports.providers = { 'tool.run@1': input => input };") {
  if (level === 0) return Buffer.from(JSON.stringify({ schema: 1, id: source }));
  if (level >= 1 && level <= 3) {
    return Buffer.from('0061736d010000000105016000017f030201000707010372756e00000a06010400412a0b', 'hex');
  }
  return Buffer.from(source);
}

function packageFixture(context, filename, {
  manifest,
  manifestRaw,
  entry,
  extraEntries = [],
  entryName,
} = {}) {
  const level = manifest?.level ?? 4;
  const policy = registry.levels[String(level)];
  const raw = manifestRaw || Buffer.from(JSON.stringify(manifest));
  const body = entry || entryFor(level, manifest?.id);
  return makeZip(path.join(context.fixtures, filename), [
    zipEntry('plugin.json', raw),
    zipEntry(entryName || policy.entry, body),
    ...extraEntries,
  ]);
}

function readJson(file) {
  return JSON.parse(fs.readFileSync(file, 'utf8'));
}

function assertMissingInstalledFiles(context, id) {
  assert.equal(fs.existsSync(path.join(context.pluginsDir, id + '.zip')), false);
  assert.equal(fs.existsSync(path.join(context.pluginsDir, id)), false);
}

test('list, local 4-level install, explicit authorization, runtime read, and prepare-only request', async t => {
  const context = setup(t);
  const id = 'tool-demo';
  const zipPath = packageFixture(context, 'tool-demo.zip', {
    manifest: manifestFor({ id, calls: ['status.read@1'] }),
  });

  const empty = ok(context, { operation: 'list' });
  assert.deepEqual(empty, { pluginsEnabled: true, plugins: [], invalidCount: 0 });

  const installed = ok(context, { operation: 'install', zipPath });
  assert.equal(installed.id, id);
  assert.equal(installed.enabled, false);
  assert.equal(installed.source, 'local');
  assert.equal(installed.trusted, false);
  assert.equal(installed.warning, 'local_zip_untrusted');
  const pluginDir = path.join(context.pluginsDir, id);
  const grantPath = path.join(pluginDir, 'grant.json');
  assert.equal(fs.existsSync(grantPath), false);

  const listed = ok(context, { operation: 'list' });
  assert.equal(listed.pluginsEnabled, true);
  assert.equal(listed.plugins.length, 1);
  assert.equal(listed.plugins[0].id, id);
  assert.equal(listed.plugins[0].enabled, false);
  assert.equal(listed.plugins[0].effectiveEnabled, false);
  assert.equal(listed.plugins[0].requiresFullAccessConfirmation, true);
  assert.equal(listed.plugins[0].requiresChatAccessConfirmation, false);
  assert.doesNotMatch(JSON.stringify(listed), /exports\.providers/);

  rejected(context, { operation: 'enable', id }, 'permission_confirmation_required');
  assert.equal(fs.existsSync(grantPath), false);

  const enabled = ok(context, { operation: 'enable', id, fullAccessApproved: true });
  assert.equal(enabled.enabled, true);
  assert.equal(enabled.effectiveEnabled, true);
  const grant = readJson(grantPath);
  assert.deepEqual({
    enabled: grant.enabled,
    level: grant.level,
    fullAccess: grant.fullAccess,
    nodeFullConfirmed: grant.nodeFullConfirmed,
    chatConfirmed: grant.chatConfirmed,
    approvedProviders: grant.approvedProviders,
    approvedCalls: grant.approvedCalls,
    approvedDataAccess: grant.approvedDataAccess,
  }, {
    enabled: true,
    level: 4,
    fullAccess: true,
    nodeFullConfirmed: true,
    chatConfirmed: false,
    approvedProviders: ['tool.run@1'],
    approvedCalls: ['status.read@1'],
    approvedDataAccess: [],
  });
  assert.match(grant.epoch, /^[0-9a-f-]{36}$/i);
  assert.equal(grant.packageHash, sha(fs.readFileSync(zipPath)));
  assert.equal(grant.manifestHash, sha(fs.readFileSync(path.join(pluginDir, 'plugin.json'))));
  assert.equal(grant.entryHash, sha(fs.readFileSync(path.join(pluginDir, 'plugin.js'))));

  const runtime = new UnifiedPluginRuntime({ dataDir: context.dataDir });
  const flow = runtime.read(id);
  assert.ok(flow, 'shared runtime must accept the deployed layout and grant');
  assert.equal(flow.packageHash, grant.packageHash);
  assert.deepEqual(Object.keys(flow.provides), ['tool.run@1']);
  await runtime.stop();

  const prepared = ok(context, {
    operation: 'prepare-tool-run',
    id,
    input: { text: 'fixture request' },
  });
  assert.deepEqual(prepared, {
    method: 'POST',
    path: '/api/plugins/run',
    body: { id, capability: 'tool.run@1', input: { text: 'fixture request' } },
  });

  fs.writeFileSync(path.join(context.pluginsDir, 'broken.zip'), 'not a zip');
  const withInvalid = ok(context, { operation: 'list' });
  assert.equal(withInvalid.invalidCount, 1);
  assert.equal(withInvalid.plugins.some(plugin => plugin.id === id), true);

  rejected(context, { operation: 'market.install', id }, 'market_install_unsupported');
  rejected(context, {
    operation: 'install',
    zipPath,
    signature: 'synthetic-signature',
  }, 'trusted_signature_unsupported');
});

test('settings writes always synchronize settings.json and an existing grant snapshot', t => {
  const context = setup(t);
  const id = 'settings-demo';
  const zipPath = packageFixture(context, 'settings-demo.zip', {
    manifest: manifestFor({
      id,
      calls: ['status.read@1'],
      settingsSchema: {
        type: 'object',
        properties: { mode: { type: 'string' } },
        additionalProperties: false,
      },
    }),
  });
  ok(context, { operation: 'install', zipPath });
  const pluginDir = path.join(context.pluginsDir, id);
  const settingsPath = path.join(pluginDir, 'settings.json');
  const grantPath = path.join(pluginDir, 'grant.json');
  ok(context, { operation: 'settings.write', id, settings: { mode: 'disabled-a' } });
  assert.equal(fs.existsSync(grantPath), false);
  assert.equal(readJson(settingsPath).mode, 'disabled-a');
  fs.writeFileSync(grantPath, '{}');
  ok(context, { operation: 'settings.write', id, settings: { mode: 'disabled-b' } });
  assert.equal(fs.existsSync(grantPath), false, 'disabled settings saves remove a bad grant');
  assert.equal(readJson(settingsPath).mode, 'disabled-b');

  ok(context, { operation: 'enable', id, fullAccessApproved: true });
  const epoch = readJson(grantPath).epoch;

  ok(context, { operation: 'settings.write', id, settings: { mode: 'a' } });
  assert.equal(readJson(settingsPath).mode, 'a');
  assert.equal(readJson(grantPath).settings.mode, 'a');

  ok(context, { operation: 'settings.write', id, settingsJson: '{"mode":"b"}' });
  const secondGrant = readJson(grantPath);
  assert.equal(secondGrant.settings.mode, 'b');
  assert.equal(secondGrant.epoch, epoch);
  assert.deepEqual(secondGrant.approvedProviders, ['tool.run@1']);
  assert.deepEqual(secondGrant.approvedCalls, ['status.read@1']);
  assert.deepEqual(secondGrant.approvedDataAccess, []);
  assert.equal(ok(context, { operation: 'settings.read', id }).settings.mode, 'b');

  ok(context, { operation: 'settings.set', id, settingsJson: '{"mode":"a"}' });
  assert.equal(readJson(settingsPath).mode, 'a');
  assert.equal(readJson(grantPath).settings.mode, 'a');
  assert.equal(ok(context, { operation: 'settings.get', id }).settings.mode, 'a');
});

test('3-level chat confirmation, permission subsets, undeclared selections, and disabled calls stay closed', t => {
  const context = setup(t);
  const id = 'chat-demo';
  const zipPath = packageFixture(context, 'chat-demo.zip', {
    manifest: manifestFor({
      id,
      level: 3,
      provides: { 'chat.reply@1': { mode: 'enhance', scope: 'all' } },
      calls: [],
      dataAccess: ['chat.history'],
    }),
  });
  ok(context, { operation: 'install', zipPath });
  const grantPath = path.join(context.pluginsDir, id, 'grant.json');

  rejected(context, { operation: 'enable', id }, 'chat_confirmation_required');
  assert.equal(fs.existsSync(grantPath), false);
  rejected(context, {
    operation: 'enable',
    id,
    chatAccessApproved: true,
    approvedProviders: ['tool.run@1'],
  }, 'invalid_permission_selection');
  assert.equal(fs.existsSync(grantPath), false);
  rejected(context, {
    operation: 'enable',
    id,
    chatAccessApproved: true,
    approvedDataAccess: ['model.prompt'],
  }, 'invalid_permission_selection');
  assert.equal(fs.existsSync(grantPath), false);
  rejected(context, {
    operation: 'enable',
    id,
    chatAccessApproved: true,
    approvedCalls: ['status.read@1'],
  }, 'invalid_permission_selection');
  assert.equal(fs.existsSync(grantPath), false);

  ok(context, {
    operation: 'enable',
    id,
    chatAccessApproved: true,
    approvedProviders: ['chat.reply@1'],
    approvedCalls: [],
    approvedDataAccess: ['chat.history'],
  });
  const grant = readJson(grantPath);
  assert.equal(grant.chatConfirmed, true);
  assert.deepEqual(grant.approvedProviders, ['chat.reply@1']);
  assert.deepEqual(grant.approvedDataAccess, ['chat.history']);

  const audioId = 'audio-grant-demo';
  const audioZip = packageFixture(context, 'audio-grant-demo.zip', {
    manifest: manifestFor({ id: audioId, calls: ['message.sendAudio@1', 'message.send@1'] }),
  });
  ok(context, { operation: 'install', zipPath: audioZip });
  ok(context, { operation: 'enable', id: audioId, fullAccessApproved: true });
  const audioGrant = path.join(context.pluginsDir, audioId, 'grant.json');
  assert.deepEqual(readJson(audioGrant).approvedCalls, ['message.send@1']);
  ok(context, { operation: 'enable', id: audioId, fullAccessApproved: true,
    approvedCalls: ['message.sendAudio@1'] });
  assert.deepEqual(readJson(audioGrant).approvedCalls, ['message.sendAudio@1']);

  const disabledId = 'disabled-call-demo';
  const disabledZip = packageFixture(context, 'disabled-call-demo.zip', {
    manifest: manifestFor({ id: disabledId, calls: ['message.submit@1'] }),
  });
  ok(context, { operation: 'install', zipPath: disabledZip });
  rejected(context, {
    operation: 'enable',
    id: disabledId,
    fullAccessApproved: true,
    approvedCalls: ['message.submit@1'],
  }, 'host_call_disabled');
  const disabledGrantPath = path.join(context.pluginsDir, disabledId, 'grant.json');
  assert.equal(fs.existsSync(disabledGrantPath), false);

  ok(context, {
    operation: 'enable',
    id: disabledId,
    fullAccessApproved: true,
    approvedProviders: [],
    approvedCalls: [],
    approvedDataAccess: [],
  });
  assert.deepEqual(readJson(disabledGrantPath).approvedProviders, []);
  assert.deepEqual(readJson(disabledGrantPath).approvedCalls, []);
});

test('dangerous ZIPs fail before any data/plugins path is created', t => {
  const context = setup(t);
  const id = 'danger-demo';
  const manifest = manifestFor({ id });
  const manifestRaw = Buffer.from(JSON.stringify(manifest));
  const source = Buffer.from("exports.providers = { 'tool.run@1': input => input };");
  const cases = [];

  cases.push({
    name: 'traversal',
    entries: [zipEntry('plugin.json', manifestRaw), zipEntry('../plugin.js', source)],
    code: 'zip_entry_path_invalid',
  });
  cases.push({
    name: 'absolute',
    entries: [zipEntry('plugin.json', manifestRaw), zipEntry('/plugin.js', source)],
    code: 'zip_entry_path_invalid',
  });
  cases.push({
    name: 'symlink',
    entries: [
      zipEntry('plugin.json', manifestRaw),
      zipEntry('plugin.js', source, { externalAttr: 0o120777 * 0x10000 }),
    ],
    code: 'zip_entry_type_invalid',
  });
  cases.push({
    name: 'duplicate-entry',
    entries: [
      zipEntry('plugin.json', manifestRaw),
      zipEntry('plugin.json', manifestRaw),
    ],
    code: 'zip_entry_duplicate',
  });
  cases.push({
    name: 'duplicate-json-key',
    entries: [
      zipEntry('plugin.json', Buffer.from(
        JSON.stringify(manifest).replace(`"id":"${id}"`, `"id":"${id}","id":"${id}"`))),
      zipEntry('plugin.js', source),
    ],
    code: 'manifest_duplicate_key',
  });
  cases.push({
    name: 'extra-root-entry',
    entries: [
      zipEntry('plugin.json', manifestRaw),
      zipEntry('plugin.js', source),
      zipEntry('extra.txt', 'extra'),
    ],
    code: 'invalid_plugin_package',
  });
  cases.push({
    name: 'unsupported-compression',
    entries: [
      zipEntry('plugin.json', manifestRaw),
      zipEntry('plugin.js', source, { compressType: 12 }),
    ],
    code: 'zip_compression_unsupported',
  });

  for (const fixtureCase of cases) {
    const zipPath = makeZip(path.join(context.fixtures, fixtureCase.name + '.zip'), fixtureCase.entries);
    const error = rejected(context, { operation: 'install', zipPath });
    assert.equal(error.code, fixtureCase.code, fixtureCase.name);
    assertMissingInstalledFiles(context, id);
    assert.equal(fs.existsSync(context.pluginsDir), false, fixtureCase.name + ' must not create plugins root');
  }
});

test('a missing python3 ZIP validator fails before plugin paths are created', t => {
  const context = setup(t);
  const id = 'validator-missing';
  const zipPath = packageFixture(context, 'validator-missing.zip', {
    manifest: manifestFor({ id }),
  });
  const response = runManager(context, { operation: 'install', zipPath }, {
    ...context.env,
    PATH: path.join(context.root, 'empty-bin'),
    WHALE_PLUGIN_PYTHON: 'python3',
  });
  assert.equal(response.ok, false);
  assert.equal(response.error.code, 'zip_validator_unavailable');
  assertMissingInstalledFiles(context, id);
  assert.equal(fs.existsSync(context.pluginsDir), false);
});

test('same-version, downgrade, author, and corrupt-old updates leave the old install untouched', t => {
  const context = setup(t);
  const id = 'update-demo';
  const settingsSchema = {
    type: 'object',
    properties: { mode: { type: 'string' } },
    additionalProperties: false,
  };
  const base = (version, author = 'Stable Author') => manifestFor({
    id,
    version,
    author,
    calls: ['status.read@1'],
    settingsSchema,
  });
  const initialZip = packageFixture(context, 'update-1.1.0.zip', { manifest: base('1.1.0') });
  ok(context, { operation: 'install', zipPath: initialZip });
  ok(context, { operation: 'enable', id, fullAccessApproved: true });
  ok(context, { operation: 'settings.write', id, settings: { mode: 'preserved' } });

  const pluginDir = path.join(context.pluginsDir, id);
  const archivePath = path.join(context.pluginsDir, id + '.zip');
  const entryPath = path.join(pluginDir, 'plugin.js');
  const grantPath = path.join(pluginDir, 'grant.json');
  const settingsPath = path.join(pluginDir, 'settings.json');
  const oldArchiveHash = sha(fs.readFileSync(archivePath));
  const oldEntry = fs.readFileSync(entryPath);
  const oldGrant = fs.readFileSync(grantPath).toString('utf8');

  const assertOldInstall = () => {
    assert.equal(sha(fs.readFileSync(archivePath)), oldArchiveHash);
    assert.deepEqual(fs.readFileSync(entryPath), oldEntry);
    assert.equal(fs.readFileSync(grantPath, 'utf8'), oldGrant);
  };

  const same = packageFixture(context, 'update-same.zip', { manifest: base('1.1.0') });
  rejected(context, { operation: 'install', zipPath: same }, 'plugin_not_newer');
  assertOldInstall();
  const downgrade = packageFixture(context, 'update-downgrade.zip', { manifest: base('1.0.9') });
  rejected(context, { operation: 'install', zipPath: downgrade }, 'plugin_not_newer');
  assertOldInstall();
  const authorChange = packageFixture(context, 'update-author.zip', { manifest: base('1.2.0', 'Other Author') });
  rejected(context, { operation: 'install', zipPath: authorChange }, 'plugin_author_changed');
  assertOldInstall();
  const update = packageFixture(context, 'update-1.2.0.zip', { manifest: base('1.2.0') });
  const updated = ok(context, { operation: 'install', zipPath: update });
  assert.equal(updated.version, '1.2.0');
  assert.equal(updated.enabled, false);
  assert.equal(fs.existsSync(grantPath), false, 'updates must revoke the old grant');
  assert.deepEqual(readJson(settingsPath), { mode: 'preserved' });
  assert.notEqual(sha(fs.readFileSync(archivePath)), oldArchiveHash);

  const corruptBytes = Buffer.from('not a zip');
  fs.writeFileSync(archivePath, corruptBytes);
  const afterCorrupt = packageFixture(context, 'update-after-corrupt.zip', { manifest: base('1.3.0') });
  rejected(context, { operation: 'install', zipPath: afterCorrupt }, 'installed_package_invalid');
  assert.deepEqual(fs.readFileSync(archivePath), corruptBytes);
  assert.deepEqual(fs.readFileSync(entryPath), oldEntry);
});

test('uninstall removes managed files but never recursively deletes plugin data', t => {
  const context = setup(t);
  const id = 'uninstall-demo';
  const zipPath = packageFixture(context, 'uninstall-demo.zip', {
    manifest: manifestFor({
      id,
      calls: ['status.read@1'],
      settingsSchema: {
        type: 'object',
        properties: { mode: { type: 'string' } },
        additionalProperties: false,
      },
    }),
  });
  ok(context, { operation: 'install', zipPath });
  ok(context, { operation: 'enable', id, fullAccessApproved: true });
  ok(context, { operation: 'settings.write', id, settings: { mode: 'keep-data' } });

  const pluginDir = path.join(context.pluginsDir, id);
  const dataDir = path.join(pluginDir, 'data');
  fs.mkdirSync(path.join(dataDir, 'user'), { recursive: true });
  fs.writeFileSync(path.join(dataDir, 'user', 'note.txt'), 'user-owned');
  fs.writeFileSync(path.join(pluginDir, 'plugin.wasm'), Buffer.from([0, 97, 115, 109]));

  const result = ok(context, { operation: 'uninstall', id });
  assert.equal(result.removed, true);
  assert.equal(result.dataPreserved, true);
  for (const filename of [
    path.join(context.pluginsDir, id + '.zip'),
    path.join(pluginDir, 'plugin.json'),
    path.join(pluginDir, 'plugin.js'),
    path.join(pluginDir, 'plugin.wasm'),
    path.join(pluginDir, 'theme.json'),
    path.join(pluginDir, 'grant.json'),
    path.join(pluginDir, 'settings.json'),
  ]) {
    assert.equal(fs.existsSync(filename), false, filename);
  }
  assert.equal(fs.readFileSync(path.join(dataDir, 'user', 'note.txt'), 'utf8'), 'user-owned');
});

test('global disable blocks install and enable but list, disable, and uninstall still work', t => {
  const context = setup(t, { plugins: true });
  const install = (id, filename) => packageFixture(context, filename, {
    manifest: manifestFor({ id, calls: [] }),
  });
  ok(context, { operation: 'install', zipPath: install('enabled-later', 'enabled-later.zip') });
  ok(context, { operation: 'install', zipPath: install('uninstall-later', 'uninstall-later.zip') });
  ok(context, { operation: 'enable', id: 'enabled-later', fullAccessApproved: true });

  setPluginsEnabled(context, false);
  rejected(context, {
    operation: 'install',
    zipPath: install('blocked-install', 'blocked-install.zip'),
  }, 'plugins_disabled');
  rejected(context, { operation: 'enable', id: 'uninstall-later', fullAccessApproved: true }, 'plugins_disabled');

  const listed = ok(context, { operation: 'list' });
  assert.equal(listed.pluginsEnabled, false);
  assert.equal(listed.plugins.length, 2);
  assert.ok(listed.plugins.every(plugin => plugin.effectiveEnabled === false));

  assert.equal(ok(context, { operation: 'disable', id: 'enabled-later' }).enabled, false);
  assert.equal(fs.existsSync(path.join(context.pluginsDir, 'enabled-later.zip')), true);
  assert.equal(fs.existsSync(path.join(context.pluginsDir, 'enabled-later', 'grant.json')), false);
  assert.equal(ok(context, { operation: 'uninstall', id: 'uninstall-later' }).removed, true);

  const missing = setup(t, { configMode: 'missing' });
  assert.equal(ok(missing, { operation: 'list' }).pluginsEnabled, false);
  rejected(missing, {
    operation: 'install',
    zipPath: packageFixture(missing, 'missing-config.zip', { manifest: manifestFor({ id: 'missing-config' }) }),
  }, 'plugins_disabled');

  const bad = setup(t, { configMode: 'bad' });
  assert.equal(ok(bad, { operation: 'list' }).pluginsEnabled, false);
  rejected(bad, {
    operation: 'enable',
    id: 'no-plugin',
    fullAccessApproved: true,
  }, 'plugins_disabled');
});

test('secret settings are persisted but never returned by list or settings.read', t => {
  const context = setup(t);
  const id = 'secret-demo';
  const secret = 'synthetic-secret-' + randomUUID();
  const zipPath = packageFixture(context, 'secret-demo.zip', {
    manifest: manifestFor({
      id,
      calls: [],
      settingsSchema: {
        type: 'object',
        properties: {
          token: { type: 'string', format: 'secret' },
          mode: { type: 'string' },
        },
        additionalProperties: false,
      },
    }),
  });
  ok(context, { operation: 'install', zipPath });
  ok(context, { operation: 'enable', id, fullAccessApproved: true });

  const written = ok(context, {
    operation: 'settings.write',
    id,
    settings: { token: secret, mode: 'visible' },
  });
  const pluginDir = path.join(context.pluginsDir, id);
  assert.equal(readJson(path.join(pluginDir, 'settings.json')).token, secret);
  assert.equal(readJson(path.join(pluginDir, 'grant.json')).settings.token, secret);
  assert.doesNotMatch(JSON.stringify(written), new RegExp(secret));
  assert.deepEqual(written.redactedFields, ['token']);
  assert.equal(written.settings.token, '[REDACTED]');

  const listed = ok(context, { operation: 'list' });
  assert.doesNotMatch(JSON.stringify(listed), new RegExp(secret));

  const read = ok(context, { operation: 'settings.read', id });
  assert.doesNotMatch(JSON.stringify(read), new RegExp(secret));
  assert.deepEqual(read.redactedFields, ['token']);
  assert.equal(read.settings.token, '[REDACTED]');
  assert.equal(read.settings.mode, 'visible');

  const preserved = ok(context, {
    operation: 'settings.write',
    id,
    settings: read.settings,
  });
  assert.equal(preserved.settings.token, '[REDACTED]');
  assert.equal(readJson(path.join(pluginDir, 'settings.json')).token, secret);
  assert.equal(readJson(path.join(pluginDir, 'grant.json')).settings.token, secret);
});

test('replace provider conflicts reject another plugin while same-id upgrades remain valid', t => {
  const context = setup(t);
  const provides = { 'chat.generate@1': { mode: 'replace', scope: 'all' } };
  const first = packageFixture(context, 'replace-first.zip', {
    manifest: manifestFor({ id: 'replace-first', provides }),
  });
  ok(context, { operation: 'install', zipPath: first });

  const second = packageFixture(context, 'replace-second.zip', {
    manifest: manifestFor({ id: 'replace-second', provides }),
  });
  rejected(context, { operation: 'install', zipPath: second }, 'replace_provider_conflict');
  assertMissingInstalledFiles(context, 'replace-second');

  const upgrade = packageFixture(context, 'replace-first-upgrade.zip', {
    manifest: manifestFor({ id: 'replace-first', version: '1.0.1', provides }),
  });
  assert.equal(ok(context, { operation: 'install', zipPath: upgrade }).version, '1.0.1');
});

test('legacy numeric theme packages are rejected before creating plugin paths', t => {
  const context = setup(t);
  const id = 'theme-demo';
  const zipPath = packageFixture(context, 'theme-demo.zip', {
    manifestRaw: Buffer.from(JSON.stringify({
      format: registry.format,
      level: 0,
      id,
      name: 'Legacy Theme',
      author: 'Fixture Author',
      version: '1.0.0',
      minAppVersion: packageVersion,
      description: 'Legacy theme fixture',
      entry: 'theme.json',
      runtime: 'theme-data',
      provides: {},
      calls: [],
    })),
    entry: Buffer.from(JSON.stringify({ schema: 1, id })),
    entryName: 'theme.json',
  });
  rejected(context, { operation: 'install', zipPath }, 'invalid_plugin_manifest');
  assertMissingInstalledFiles(context, id);
  assert.equal(fs.existsSync(context.pluginsDir), false);
});
