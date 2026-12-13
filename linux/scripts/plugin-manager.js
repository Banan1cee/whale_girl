'use strict';

const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const { createHash, randomUUID } = require('node:crypto');
const { TextDecoder } = require('node:util');
const {
  registry,
  parseStrict,
  validateManifest,
  validateSettings,
  compareVersion,
  CHAT_DATA_PROVIDERS,
  declaresChatData,
} = require('../../src/services/pluginProtocol');

const ROOT = path.resolve(__dirname, '..', '..');
const PACKAGE = JSON.parse(fs.readFileSync(path.join(ROOT, 'package.json'), 'utf8'));
const APP_VERSION = PACKAGE.version;
const APP_EPOCH = Number.isInteger(PACKAGE.updateEpoch) ? PACKAGE.updateEpoch : 1;
const LIMITS = registry.limits;
const MANIFEST_LIMIT = registry.manifest;
const REDACTED_VALUE = '[REDACTED]';
const UTF8 = new TextDecoder('utf-8', { fatal: true });
const ID_PATTERN = new RegExp(MANIFEST_LIMIT.idPattern);
const RESERVED_ID = /^(?:con|prn|aux|nul|com[1-9]|lpt[1-9])$/;
const EPOCH_PATTERN = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const HASH_PATTERN = /^[0-9a-f]{64}$/;
const KNOWN_ENTRIES = [...new Set(Object.values(registry.levels).map(level => level.entry))];
const MAX_REQUEST_BYTES = 2 * 1024 * 1024;
const DEFAULT_CALL_EXCLUSIONS = new Set(['message.sendCover@1', 'message.sendImage@1']);

const ERROR_MESSAGES = Object.freeze({
  invalid_request: 'Invalid request.',
  invalid_plugin_id: 'Invalid plugin id.',
  unsupported_operation: 'Unsupported operation.',
  plugins_disabled: 'Plugins are disabled.',
  plugin_not_found: 'Plugin not found.',
  local_zip_required: 'A local ZIP path is required.',
  local_zip_not_found: 'The local ZIP was not found.',
  package_too_large: 'The plugin package is too large.',
  zip_validator_unavailable: 'The ZIP validator is unavailable.',
  zip_entry_path_invalid: 'The ZIP contains an unsafe entry path.',
  zip_entry_duplicate: 'The ZIP contains duplicate entries.',
  zip_entry_type_invalid: 'The ZIP contains a non-regular entry.',
  zip_entry_encrypted: 'Encrypted ZIP entries are not supported.',
  zip_compression_unsupported: 'The ZIP compression method is not supported.',
  zip_corrupt: 'The ZIP package is corrupt.',
  manifest_too_large: 'The plugin manifest is too large.',
  manifest_not_utf8: 'The plugin manifest is not UTF-8.',
  manifest_duplicate_key: 'The plugin manifest contains duplicate keys.',
  entry_name_mismatch: 'The plugin entry does not match its level.',
  entry_too_large: 'The plugin entry is too large.',
  invalid_plugin_package: 'The plugin package is invalid.',
  invalid_plugin_manifest: 'The plugin manifest is invalid.',
  plugin_incompatible: 'The plugin is incompatible with this app.',
  installed_package_invalid: 'The installed package is invalid.',
  plugin_not_newer: 'The update must have a strictly newer version.',
  plugin_author_changed: 'The plugin author cannot change without reinstalling.',
  plugin_type_changed: 'The plugin type cannot change.',
  replace_provider_conflict: 'Another plugin already owns a replace provider.',
  too_many_plugins: 'The installed plugin limit has been reached.',
  permission_confirmation_required: 'Full system access must be confirmed.',
  chat_confirmation_required: 'Chat data access must be confirmed.',
  invalid_permission_selection: 'The permission selection contains an invalid item.',
  host_call_disabled: 'The selected host call is disabled.',
  plugin_deployment_invalid: 'The installed plugin files are inconsistent.',
  plugin_not_enabled: 'The plugin is not enabled.',
  capability_not_approved: 'The capability is not approved.',
  invalid_settings: 'Plugin settings are invalid.',
  settings_too_large: 'Plugin settings are too large.',
  invalid_invocation_input: 'The invocation input is invalid.',
  invocation_too_large: 'The invocation input is too large.',
  theme_activation_unsupported: 'Theme activation is handled by the Linux appearance page.',
  market_install_unsupported: 'Market installation is not supported by this backend.',
  trusted_signature_unsupported: 'Trusted signature installation is not supported by this backend.',
  unsafe_plugin_path: 'A plugin path is not a safe regular file or directory.',
  plugin_file_too_large: 'A plugin file exceeds its size limit.',
  package_write_failed: 'The plugin package could not be installed.',
  settings_write_failed: 'Plugin settings could not be saved.',
  storage_unavailable: 'Plugin storage is unavailable.',
  internal_error: 'Internal plugin manager error.',
});

class PluginManagerError extends Error {
  constructor(code, message = ERROR_MESSAGES[code] || ERROR_MESSAGES.internal_error) {
    super(message);
    this.name = 'PluginManagerError';
    this.code = code;
  }
}

const fail = code => {
  throw new PluginManagerError(code);
};

const own = (value, key) => Object.prototype.hasOwnProperty.call(value, key);
const isObject = value => value !== null && typeof value === 'object' && !Array.isArray(value);
const digest = value => createHash('sha256').update(value).digest('hex');
const equalBytes = (left, right) => Buffer.isBuffer(left) && Buffer.isBuffer(right) && left.equals(right);
const defineDataProperty = (target, key, value) => Object.defineProperty(target, key, {
  value,
  enumerable: true,
  writable: true,
  configurable: true,
});

function normalizeId(value) {
  if (typeof value !== 'string' || !ID_PATTERN.test(value) || RESERVED_ID.test(value)) fail('invalid_plugin_id');
  return value;
}

function expandConfiguredPath(raw, home) {
  const value = String(raw || '').trim();
  if (!value) return '';
  if (value === '~') return home;
  if (value.startsWith('~/')) return path.join(home, value.slice(2));
  return path.isAbsolute(value) ? path.resolve(value) : path.resolve(home, value);
}

function resolvePluginPaths(env = process.env) {
  const home = String(env.HOME || os.homedir());
  const explicitConfig = expandConfiguredPath(env.WHALE_CONFIG_HOME, home);
  const explicitData = expandConfiguredPath(env.WHALE_DATA_HOME, home);
  const configBase = expandConfiguredPath(env.XDG_CONFIG_HOME, home) || path.join(home, '.config');
  const dataBase = expandConfiguredPath(env.XDG_DATA_HOME, home) || path.join(home, '.local', 'share');
  const configDir = explicitConfig || path.join(configBase, 'whale-girl');
  const dataDir = explicitData || path.join(dataBase, 'whale-girl');
  return {
    configDir,
    configFile: path.join(configDir, 'config.json'),
    dataDir,
    pluginsDir: path.join(dataDir, 'plugins'),
  };
}

function lstatMaybe(target) {
  try {
    return fs.lstatSync(target);
  } catch (failure) {
    if (failure?.code === 'ENOENT') return null;
    throw new PluginManagerError('storage_unavailable');
  }
}

function assertDirectoryStat(stat) {
  if (!stat || !stat.isDirectory() || stat.isSymbolicLink()) fail('unsafe_plugin_path');
}

function assertRegularStat(stat) {
  if (!stat || !stat.isFile() || stat.isSymbolicLink()) fail('unsafe_plugin_path');
}

function ensureDirectory(target, mode = 0o700) {
  const absolute = path.resolve(target);
  const missing = [];
  let cursor = absolute;
  for (;;) {
    const stat = lstatMaybe(cursor);
    if (stat) {
      assertDirectoryStat(stat);
      break;
    }
    missing.push(cursor);
    const parent = path.dirname(cursor);
    if (parent === cursor) fail('unsafe_plugin_path');
    cursor = parent;
  }
  for (let index = missing.length - 1; index >= 0; index -= 1) {
    try {
      fs.mkdirSync(missing[index], { mode, recursive: false });
    } catch (failure) {
      if (failure?.code !== 'EEXIST') throw new PluginManagerError('storage_unavailable');
      assertDirectoryStat(lstatMaybe(missing[index]));
    }
  }
  return missing.length > 0;
}

function existingDirectory(target) {
  const stat = lstatMaybe(target);
  if (!stat) return false;
  assertDirectoryStat(stat);
  return true;
}

function readRegularFile(target, {
  maxBytes,
  missingOk = false,
  missingCode = 'plugin_not_found',
  tooLargeCode = 'plugin_file_too_large',
} = {}) {
  const before = lstatMaybe(target);
  if (!before) {
    if (missingOk) return null;
    fail(missingCode);
  }
  assertRegularStat(before);
  if (Number.isSafeInteger(maxBytes) && before.size > maxBytes) fail(tooLargeCode);

  let fd;
  try {
    const noFollow = fs.constants.O_NOFOLLOW || 0;
    fd = fs.openSync(target, fs.constants.O_RDONLY | noFollow);
    const opened = fs.fstatSync(fd);
    assertRegularStat(opened);
    if (opened.dev !== before.dev || opened.ino !== before.ino || opened.size !== before.size) {
      fail('unsafe_plugin_path');
    }
    if (Number.isSafeInteger(maxBytes) && opened.size > maxBytes) fail(tooLargeCode);
    const bytes = fs.readFileSync(fd);
    if (bytes.length !== opened.size) fail('unsafe_plugin_path');
    return bytes;
  } catch (failure) {
    if (failure instanceof PluginManagerError) throw failure;
    if (failure?.code === 'ELOOP' || failure?.code === 'EISDIR') fail('unsafe_plugin_path');
    fail('storage_unavailable');
  } finally {
    if (fd !== undefined) {
      try { fs.closeSync(fd); } catch { /* The read result is already determined. */ }
    }
  }
}

function assertFileTarget(target) {
  const stat = lstatMaybe(target);
  if (stat) assertRegularStat(stat);
}

function unlinkRegularIfExists(target, { bestEffort = false } = {}) {
  const stat = lstatMaybe(target);
  if (!stat) return false;
  try {
    assertRegularStat(stat);
    fs.unlinkSync(target);
    return true;
  } catch (failure) {
    if (bestEffort) return false;
    if (failure instanceof PluginManagerError) throw failure;
    fail('storage_unavailable');
  }
}

function stageBytes(target, bytes, mode) {
  const directory = path.dirname(target);
  for (let attempt = 0; attempt < 4; attempt += 1) {
    const temporary = path.join(directory, `.plugin-manager-${randomUUID()}.tmp`);
    let fd;
    try {
      fd = fs.openSync(temporary,
        fs.constants.O_WRONLY | fs.constants.O_CREAT | fs.constants.O_EXCL | (fs.constants.O_NOFOLLOW || 0),
        mode);
      fs.fchmodSync(fd, mode);
      fs.writeFileSync(fd, bytes);
      fs.fsyncSync(fd);
      fs.closeSync(fd);
      fd = undefined;
      return temporary;
    } catch (failure) {
      if (fd !== undefined) {
        try { fs.closeSync(fd); } catch { /* ignore */ }
      }
      try { fs.unlinkSync(temporary); } catch { /* ignore */ }
      if (failure?.code !== 'EEXIST') fail('storage_unavailable');
    }
  }
  fail('storage_unavailable');
}

function writeAtomic(target, bytes, mode = 0o600) {
  assertFileTarget(target);
  const temporary = stageBytes(target, bytes, mode);
  try {
    fs.renameSync(temporary, target);
  } catch {
    try { fs.unlinkSync(temporary); } catch { /* ignore */ }
    fail('storage_unavailable');
  }
}

function pluginPaths(pluginRoots, id) {
  normalizeId(id);
  const pluginDir = path.join(pluginRoots.pluginsDir, id);
  return {
    id,
    pluginDir,
    dataDir: path.join(pluginDir, registry.files.dataDirectory),
    archive: path.join(pluginRoots.pluginsDir, id + '.zip'),
    manifest: path.join(pluginDir, registry.files.manifest),
    grant: path.join(pluginDir, registry.files.grant),
    settings: path.join(pluginDir, 'settings.json'),
    entries: Object.fromEntries(KNOWN_ENTRIES.map(entry => [entry, path.join(pluginDir, entry)])),
  };
}

function pluginsRoot(pluginRoots, create) {
  if (!create && !existingDirectory(pluginRoots.dataDir)) return null;
  if (create) ensureDirectory(pluginRoots.dataDir);
  if (!create && !existingDirectory(pluginRoots.pluginsDir)) return null;
  if (create) ensureDirectory(pluginRoots.pluginsDir);
  return pluginRoots.pluginsDir;
}

function readFeatureSwitch(paths) {
  try {
    const raw = readRegularFile(paths.configFile, {
      maxBytes: 4 * 1024 * 1024,
      missingOk: true,
      tooLargeCode: 'plugin_file_too_large',
    });
    if (!raw) return false;
    const config = parseStrict(raw);
    return isObject(config) && isObject(config.features) && config.features.plugins === true;
  } catch {
    return false;
  }
}

const PYTHON_ZIP_VALIDATOR = String.raw`
import base64
import io
import json
import re
import sys
import unicodedata
import zipfile

class DuplicateKey(Exception):
    pass

def emit(value):
    sys.stdout.write(json.dumps(value, ensure_ascii=True, separators=(",", ":")))

def reject(code):
    emit({"ok": False, "code": code})
    raise SystemExit(0)

def strict_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise DuplicateKey()
        result[key] = value
    return result

try:
    policy = json.loads(sys.argv[1])
    maximum = int(policy["maxPackageBytes"])
    data = sys.stdin.buffer.read(maximum + 1)
    if len(data) > maximum:
        reject("package_too_large")
    try:
        archive = zipfile.ZipFile(io.BytesIO(data), "r")
    except Exception:
        reject("zip_corrupt")
    with archive:
        infos = archive.infolist()
        if len(infos) != 2:
            reject("invalid_plugin_package")
        raw_names = set()
        normalized_names = set()
        by_name = {}
        for info in infos:
            name = info.orig_filename
            if (not isinstance(name, str) or not name or "\x00" in name or "\\" in name
                    or name.startswith("/") or re.match(r"^[A-Za-z]:", name)):
                reject("zip_entry_path_invalid")
            parts = name.split("/")
            if any(part in ("", ".", "..") for part in parts) or len(parts) != 1:
                reject("zip_entry_path_invalid")
            normalized = unicodedata.normalize("NFKC", name).casefold()
            if name in raw_names or normalized in normalized_names:
                reject("zip_entry_duplicate")
            raw_names.add(name)
            normalized_names.add(normalized)
            by_name[name] = info
            if info.is_dir() or name.endswith("/") or (info.external_attr & 0x10):
                reject("zip_entry_type_invalid")
            file_type = (info.external_attr >> 16) & 0o170000
            if file_type and file_type != 0o100000:
                reject("zip_entry_type_invalid")
            if info.flag_bits & 0x1 or info.flag_bits & 0x40:
                reject("zip_entry_encrypted")
            if info.compress_type not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED):
                reject("zip_compression_unsupported")
            if info.file_size < 0 or info.compress_size < 0:
                reject("zip_corrupt")
        manifest_info = by_name.get("plugin.json")
        if manifest_info is None:
            reject("invalid_plugin_package")
        if manifest_info.file_size > int(policy["maxManifestBytes"]):
            reject("manifest_too_large")
        try:
            manifest_raw = archive.read(manifest_info)
        except RuntimeError:
            reject("zip_entry_encrypted")
        except Exception:
            reject("zip_corrupt")
        if len(manifest_raw) > int(policy["maxManifestBytes"]):
            reject("manifest_too_large")
        try:
            manifest_text = manifest_raw.decode("utf-8-sig")
        except UnicodeDecodeError:
            reject("manifest_not_utf8")
        try:
            manifest = json.loads(manifest_text, object_pairs_hook=strict_object)
        except DuplicateKey:
            reject("manifest_duplicate_key")
        except Exception:
            reject("invalid_plugin_manifest")
        if not isinstance(manifest, dict):
            reject("invalid_plugin_manifest")
        level = manifest.get("level")
        if isinstance(level, bool) or not isinstance(level, int):
            reject("invalid_plugin_manifest")
        level_policy = policy["levels"].get(str(level))
        if not isinstance(level_policy, dict):
            reject("invalid_plugin_manifest")
        entry_name = level_policy["entry"]
        entry_info = by_name.get(entry_name)
        if entry_info is None or set(by_name) != {"plugin.json", entry_name}:
            reject("entry_name_mismatch")
        if entry_info.file_size > int(level_policy["maxEntryBytes"]):
            reject("entry_too_large")
        try:
            entry_raw = archive.read(entry_info)
        except RuntimeError:
            reject("zip_entry_encrypted")
        except Exception:
            reject("zip_corrupt")
        if len(entry_raw) > int(level_policy["maxEntryBytes"]):
            reject("entry_too_large")
        emit({
            "ok": True,
            "manifest": base64.b64encode(manifest_raw).decode("ascii"),
            "entry": base64.b64encode(entry_raw).decode("ascii"),
            "entryName": entry_name
        })
except SystemExit:
    raise
except Exception:
    emit({"ok": False, "code": "zip_corrupt"})
`;

const PUBLIC_ZIP_CODES = new Set([
  'package_too_large',
  'zip_entry_path_invalid',
  'zip_entry_duplicate',
  'zip_entry_type_invalid',
  'zip_entry_encrypted',
  'zip_compression_unsupported',
  'zip_corrupt',
  'manifest_too_large',
  'manifest_not_utf8',
  'manifest_duplicate_key',
  'entry_name_mismatch',
  'entry_too_large',
  'invalid_plugin_manifest',
  'invalid_plugin_package',
]);

function validateZipBytes(bytes) {
  if (bytes.length > LIMITS.maxPackageBytes) fail('package_too_large');
  const policy = {
    maxPackageBytes: LIMITS.maxPackageBytes,
    maxManifestBytes: LIMITS.maxManifestBytes,
    levels: Object.fromEntries(Object.entries(registry.levels).map(([level, value]) => [level, {
      entry: value.entry,
      maxEntryBytes: value.maxEntryBytes,
    }])),
  };
  const python = process.env.WHALE_PLUGIN_PYTHON || 'python3';
  const result = spawnSync(python, ['-I', '-B', '-c', PYTHON_ZIP_VALIDATOR, JSON.stringify(policy)], {
    input: bytes,
    encoding: 'utf8',
    windowsHide: true,
    timeout: 15000,
    maxBuffer: LIMITS.maxPackageBytes * 2,
  });
  if (result.error?.code === 'ENOENT' || result.error?.code === 'EACCES' || result.signal) {
    fail('zip_validator_unavailable');
  }
  if (result.error || result.status !== 0 || typeof result.stdout !== 'string') fail('zip_corrupt');
  let parsed;
  try {
    parsed = JSON.parse(result.stdout);
  } catch {
    fail('zip_validator_unavailable');
  }
  if (!isObject(parsed) || parsed.ok !== true) {
    const code = isObject(parsed) && PUBLIC_ZIP_CODES.has(parsed.code) ? parsed.code : 'invalid_plugin_package';
    fail(code);
  }
  if (typeof parsed.manifest !== 'string' || typeof parsed.entry !== 'string'
    || typeof parsed.entryName !== 'string') fail('invalid_plugin_package');
  return {
    manifest: Buffer.from(parsed.manifest, 'base64'),
    entry: Buffer.from(parsed.entry, 'base64'),
    entryName: parsed.entryName,
  };
}

function parseManifestBytes(raw, entryBytes) {
  try {
    parseStrict(raw);
    return validateManifest(raw, { appVersion: APP_VERSION, appEpoch: APP_EPOCH, entryBytes });
  } catch (failure) {
    if (failure?.code === 'app_version_incompatible') fail('plugin_incompatible');
    if (failure?.code === 'entry_size_invalid') fail('entry_too_large');
    if (String(failure?.code || '').startsWith('manifest_duplicate_key')) fail('manifest_duplicate_key');
    fail('invalid_plugin_manifest');
  }
}

function validateEntry(manifest, entry) {
  const policy = registry.levels[manifest.level];
  if (manifest.entry !== policy.entry) fail('entry_name_mismatch');
  if (entry.length === 0 || entry.length > policy.maxEntryBytes) fail('entry_too_large');
  if (manifest.level === 0) {
    let theme;
    try {
      theme = parseStrict(entry);
    } catch {
      fail('invalid_plugin_package');
    }
    if (!isObject(theme) || theme.schema !== 1 || theme.id !== manifest.id) fail('invalid_plugin_package');
    return;
  }
  if (manifest.level >= 1 && manifest.level <= 3) {
    const header = Buffer.from([0, 97, 115, 109, 1, 0, 0, 0]);
    if (entry.length < header.length || !entry.subarray(0, header.length).equals(header)) fail('invalid_plugin_package');
    return;
  }
  let source;
  try {
    source = UTF8.decode(entry);
  } catch {
    fail('invalid_plugin_package');
  }
  if (!source.trim()) fail('invalid_plugin_package');
}

function validatePackageBytes(bytes, expectedId) {
  if (!Buffer.isBuffer(bytes) || bytes.length > LIMITS.maxPackageBytes) fail('package_too_large');
  const zipped = validateZipBytes(bytes);
  const manifest = parseManifestBytes(zipped.manifest, zipped.entry);
  if (manifest.entry !== zipped.entryName) fail('entry_name_mismatch');
  if (expectedId !== undefined && manifest.id !== expectedId) fail('invalid_plugin_manifest');
  validateEntry(manifest, zipped.entry);
  return {
    bytes,
    manifestRaw: zipped.manifest,
    manifest,
    entry: zipped.entry,
    packageHash: digest(bytes),
    manifestHash: digest(zipped.manifest),
    entryHash: digest(zipped.entry),
    type: manifest.level === 0 ? 'theme' : 'plugin',
  };
}

function readSourceZip(zipPath) {
  if (typeof zipPath !== 'string' || !zipPath.trim() || /^[a-z][a-z0-9+.-]*:\/\//i.test(zipPath.trim())) {
    fail('local_zip_required');
  }
  const bytes = readRegularFile(path.resolve(zipPath), {
    maxBytes: LIMITS.maxPackageBytes,
    missingCode: 'local_zip_not_found',
    tooLargeCode: 'package_too_large',
  });
  return Buffer.from(bytes);
}

function readInstalledPackage(pluginRoots, id) {
  normalizeId(id);
  const paths = pluginPaths(pluginRoots, id);
  const bytes = readRegularFile(paths.archive, {
    maxBytes: LIMITS.maxPackageBytes,
    missingCode: 'plugin_not_found',
    tooLargeCode: 'installed_package_invalid',
  });
  return validatePackageBytes(bytes, id);
}

function uniqueSubset(value, allowed) {
  if (!Array.isArray(value)) return null;
  const allowedSet = new Set(allowed);
  const seen = new Set();
  for (const item of value) {
    if (typeof item !== 'string' || !allowedSet.has(item) || seen.has(item)) return null;
    seen.add(item);
  }
  return value.slice();
}

function defaultApprovals(manifest) {
  const enabledCalls = manifest.calls.filter(name => registry.calls[name]?.enabled === true);
  return {
    providers: Object.keys(manifest.provides),
    calls: enabledCalls.filter(name => !DEFAULT_CALL_EXCLUSIONS.has(name)),
    dataAccess: (manifest.dataAccess || []).slice(),
  };
}

function selectedApprovals(request, manifest) {
  const defaults = defaultApprovals(manifest);
  const enabledCalls = manifest.calls.filter(name => registry.calls[name]?.enabled === true);
  const select = (value, fallback, allowed, disabled = []) => {
    if (value === undefined) return fallback.slice();
    if (Array.isArray(value) && value.some(name => disabled.includes(name))) fail('host_call_disabled');
    const result = uniqueSubset(value, allowed);
    if (!result) fail('invalid_permission_selection');
    return result;
  };
  const providers = select(request.approvedProviders, defaults.providers, Object.keys(manifest.provides));
  const disabledCalls = manifest.calls.filter(name => registry.calls[name]?.enabled !== true);
  const calls = select(request.approvedCalls, defaults.calls, enabledCalls, disabledCalls);
  const dataAccess = select(request.approvedDataAccess, defaults.dataAccess, manifest.dataAccess || []);
  return { providers, calls, dataAccess };
}

function parseJsonFile(target, {
  maxBytes,
  missingOk = false,
  missingCode = 'plugin_not_found',
  tooLargeCode = 'plugin_file_too_large',
} = {}) {
  const raw = readRegularFile(target, {
    maxBytes,
    missingOk,
    missingCode,
    tooLargeCode,
  });
  if (raw === null) return { raw: null, value: null };
  let value;
  try {
    value = parseStrict(raw);
  } catch {
    fail('invalid_settings');
  }
  return { raw, value };
}

function readSettingsFile(pluginRoots, id, manifest, { missingOk = true } = {}) {
  const paths = pluginPaths(pluginRoots, id);
  const parsed = parseJsonFile(paths.settings, {
    maxBytes: LIMITS.maxSettingsBytes,
    missingOk,
    tooLargeCode: 'settings_too_large',
  });
  if (parsed.raw === null) return { exists: false, raw: null, value: {} };
  if (!isObject(parsed.value)) fail('invalid_settings');
  try {
    validateSettings(parsed.value, manifest.settingsSchema);
  } catch {
    fail('invalid_settings');
  }
  return { exists: true, raw: parsed.raw, value: parsed.value };
}

function grantMatches(plugin, grant) {
  if (!isObject(grant) || grant.enabled !== true || grant.level !== plugin.manifest.level) return null;
  const full = plugin.manifest.level === 4;
  if (grant.fullAccess !== full || grant.nodeFullConfirmed !== full) return null;
  if (typeof grant.epoch !== 'string' || !EPOCH_PATTERN.test(grant.epoch)) return null;
  if (grant.packageHash !== plugin.packageHash || grant.manifestHash !== plugin.manifestHash
    || grant.entryHash !== plugin.entryHash) return null;

  const approvedProviders = uniqueSubset(grant.approvedProviders, Object.keys(plugin.manifest.provides));
  const enabledCalls = plugin.manifest.calls.filter(name => registry.calls[name]?.enabled === true);
  const approvedCalls = uniqueSubset(grant.approvedCalls, enabledCalls);
  let approvedDataAccess;
  if (own(grant, 'approvedDataAccess')) {
    approvedDataAccess = uniqueSubset(grant.approvedDataAccess, plugin.manifest.dataAccess || []);
  } else if ((plugin.manifest.dataAccess || []).length === 0) {
    approvedDataAccess = [];
  } else {
    approvedDataAccess = null;
  }
  if (!approvedProviders || !approvedCalls || !approvedDataAccess) return null;

  const expectedChat = plugin.manifest.level === 3
    && approvedProviders.some(name => CHAT_DATA_PROVIDERS.includes(name));
  if (grant.chatConfirmed !== expectedChat) return null;
  if (!isObject(grant.settings)) return null;
  try {
    validateSettings(grant.settings, plugin.manifest.settingsSchema);
  } catch {
    return null;
  }
  return {
    approvedProviders,
    approvedCalls,
    approvedDataAccess,
    settings: grant.settings,
  };
}

function deploymentMatches(pluginRoots, plugin) {
  const paths = pluginPaths(pluginRoots, plugin.manifest.id);
  if (!existingDirectory(paths.pluginDir) || !existingDirectory(paths.dataDir)) return false;
  const manifest = readRegularFile(paths.manifest, {
    maxBytes: LIMITS.maxManifestBytes,
    missingOk: true,
    tooLargeCode: 'plugin_deployment_invalid',
  });
  if (!manifest || !equalBytes(manifest, plugin.manifestRaw)) return false;
  const entry = readRegularFile(paths.entries[plugin.manifest.entry], {
    maxBytes: registry.levels[plugin.manifest.level].maxEntryBytes,
    missingOk: true,
    tooLargeCode: 'plugin_deployment_invalid',
  });
  return Boolean(entry && equalBytes(entry, plugin.entry));
}

function inspectGrant(pluginRoots, plugin) {
  const paths = pluginPaths(pluginRoots, plugin.manifest.id);
  let raw;
  try {
    raw = readRegularFile(paths.grant, {
      maxBytes: LIMITS.maxSettingsBytes * 2,
      missingOk: true,
      tooLargeCode: 'plugin_file_too_large',
    });
  } catch (failure) {
    if (failure?.code === 'plugin_file_too_large') return { exists: true, valid: false, value: null, raw: null };
    throw failure;
  }
  if (!raw) return { exists: false, valid: false, value: null, raw: null };
  let value;
  try {
    value = parseStrict(raw);
  } catch {
    return { exists: true, valid: false, value: null, raw };
  }
  if (!deploymentMatches(pluginRoots, plugin)) return { exists: true, valid: false, value: null, raw };
  const normalized = grantMatches(plugin, value);
  return normalized
    ? { exists: true, valid: true, value, normalized, raw }
    : { exists: true, valid: false, value: null, raw };
}

function pluginSummary(plugin, grant, pluginsEnabled) {
  const manifest = plugin.manifest;
  const normalized = grant?.valid ? grant.normalized : null;
  return {
    id: manifest.id,
    name: manifest.name,
    author: manifest.author,
    version: manifest.version,
    level: manifest.level,
    runtime: manifest.runtime,
    description: manifest.description,
    provides: JSON.parse(JSON.stringify(manifest.provides)),
    calls: manifest.calls.slice(),
    dataAccess: (manifest.dataAccess || []).slice(),
    settingsSchema: manifest.settingsSchema === undefined ? null : JSON.parse(JSON.stringify(manifest.settingsSchema)),
    enabled: Boolean(grant?.valid),
    effectiveEnabled: Boolean(pluginsEnabled && grant?.valid),
    approvedProviders: normalized ? normalized.approvedProviders.slice() : [],
    approvedCalls: normalized ? normalized.approvedCalls.slice() : [],
    approvedDataAccess: normalized ? normalized.approvedDataAccess.slice() : [],
    requiresFullAccessConfirmation: manifest.level === 4,
    requiresChatAccessConfirmation: manifest.level === 3 && declaresChatData(manifest.provides),
  };
}

function listPlugins({ paths }) {
  const pluginsEnabled = readFeatureSwitch(paths);
  const root = pluginsRoot(paths, false);
  if (!root) return { pluginsEnabled, plugins: [], invalidCount: 0 };
  let dirents;
  try {
    dirents = fs.readdirSync(root, { withFileTypes: true });
  } catch {
    fail('storage_unavailable');
  }
  const plugins = [];
  let invalidCount = 0;
  for (const dirent of dirents.filter(item => item.name.endsWith('.zip')).sort((left, right) => left.name.localeCompare(right.name))) {
    const id = dirent.name.slice(0, -4);
    try {
      if (!ID_PATTERN.test(id) || RESERVED_ID.test(id)) {
        invalidCount += 1;
        continue;
      }
      const plugin = readInstalledPackage(paths, id);
      const grant = inspectGrant(paths, plugin);
      plugins.push(pluginSummary(plugin, grant, pluginsEnabled));
    } catch {
      invalidCount += 1;
    }
  }
  plugins.sort((left, right) => left.name.localeCompare(right.name));
  return { pluginsEnabled, plugins, invalidCount };
}

function installedPackages(paths) {
  const root = pluginsRoot(paths, false);
  if (!root) return [];
  let names;
  try {
    names = fs.readdirSync(root).filter(name => name.endsWith('.zip'));
  } catch {
    fail('storage_unavailable');
  }
  const result = [];
  for (const name of names) {
    const id = name.slice(0, -4);
    if (!ID_PATTERN.test(id) || RESERVED_ID.test(id)) continue;
    try {
      result.push(readInstalledPackage(paths, id));
    } catch (failure) {
      if (failure?.code === 'unsafe_plugin_path') throw failure;
    }
  }
  return result;
}

function findReplaceConflict(candidate, installed) {
  for (const [capability, descriptor] of Object.entries(candidate.manifest.provides)) {
    if (descriptor.mode !== 'replace') continue;
    for (const plugin of installed) {
      if (plugin.manifest.id === candidate.manifest.id) continue;
      const other = plugin.manifest.provides[capability];
      if (other && other.mode === 'replace' && other.scope === descriptor.scope) {
        fail('replace_provider_conflict');
      }
    }
  }
}

function normalizedAuthor(value) {
  return String(value || '').trim().toLowerCase();
}

function assertInstallPaths(paths, id) {
  const target = pluginPaths(paths, id);
  const pluginExists = existingDirectory(target.pluginDir);
  if (pluginExists) existingDirectory(target.dataDir);
  assertFileTarget(target.archive);
  assertFileTarget(target.manifest);
  assertFileTarget(target.grant);
  assertFileTarget(target.settings);
  for (const entry of Object.values(target.entries)) assertFileTarget(entry);
  return { target, pluginExists };
}

function removeKnownEntries(paths, id, keep) {
  const target = pluginPaths(paths, id);
  for (const [name, filename] of Object.entries(target.entries)) {
    if (name === keep) continue;
    try { unlinkRegularIfExists(filename, { bestEffort: true }); } catch { /* fail closed via no grant */ }
  }
}

function rollbackInstall(paths, id, previous) {
  const target = pluginPaths(paths, id);
  try {
    if (previous) {
      writeAtomic(target.archive, previous.bytes, 0o600);
      writeAtomic(target.manifest, previous.manifestRaw, 0o644);
      writeAtomic(target.entries[previous.manifest.entry], previous.entry, 0o600);
      removeKnownEntries(paths, id, previous.manifest.entry);
    } else {
      for (const filename of [target.archive, target.manifest, ...Object.values(target.entries)]) {
        try { unlinkRegularIfExists(filename, { bestEffort: true }); } catch { /* keep the path for manual repair */ }
      }
      try { fs.rmdirSync(target.dataDir); } catch { /* preserve non-empty data */ }
      try { fs.rmdirSync(target.pluginDir); } catch { /* preserve unrelated files */ }
    }
  } catch { /* The grant is already gone, so a partial deployment stays fail-closed. */ }
}

function deployPackage(paths, plugin, previous) {
  const id = plugin.manifest.id;
  const target = pluginPaths(paths, id);
  ensureDirectory(paths.dataDir);
  ensureDirectory(paths.pluginsDir);
  ensureDirectory(target.pluginDir);
  ensureDirectory(target.dataDir);
  assertFileTarget(target.archive);
  assertFileTarget(target.manifest);
  assertFileTarget(target.grant);
  assertFileTarget(target.settings);
  for (const entry of Object.values(target.entries)) assertFileTarget(entry);

  const stages = [];
  try {
    stages.push(stageBytes(target.entries[plugin.manifest.entry], plugin.entry, 0o600));
    stages.push(stageBytes(target.manifest, plugin.manifestRaw, 0o644));
    stages.push(stageBytes(target.archive, plugin.bytes, 0o600));
  } catch {
    for (const temporary of stages) {
      try { fs.unlinkSync(temporary); } catch { /* ignore */ }
    }
    rollbackInstall(paths, id, previous);
    fail('package_write_failed');
  }

  try {
    unlinkRegularIfExists(target.grant);
    fs.renameSync(stages[0], target.entries[plugin.manifest.entry]);
    fs.renameSync(stages[1], target.manifest);
    fs.renameSync(stages[2], target.archive);
    removeKnownEntries(paths, id, plugin.manifest.entry);
  } catch {
    for (const temporary of stages) {
      try { fs.unlinkSync(temporary); } catch { /* ignore */ }
    }
    rollbackInstall(paths, id, previous);
    fail('package_write_failed');
  }
}

function installLocal(request, context) {
  const { paths } = context;
  if (!readFeatureSwitch(paths)) fail('plugins_disabled');
  if (request.source !== undefined && request.source !== 'local') fail('market_install_unsupported');
  if (request.download !== undefined || request.url !== undefined) fail('market_install_unsupported');
  if (request.signature !== undefined || request.trusted === true) fail('trusted_signature_unsupported');
  const source = readSourceZip(request.zipPath);
  const plugin = validatePackageBytes(source);
  const id = plugin.manifest.id;
  if (request.id !== undefined && normalizeId(request.id) !== id) fail('invalid_plugin_manifest');

  const existing = (() => {
    const target = pluginPaths(paths, id);
    const stat = lstatMaybe(target.archive);
    if (!stat) return null;
    assertRegularStat(stat);
    try {
      return readInstalledPackage(paths, id);
    } catch {
      fail('installed_package_invalid');
    }
  })();

  if (existing) {
    if (normalizedAuthor(existing.manifest.author) !== normalizedAuthor(plugin.manifest.author)) {
      fail('plugin_author_changed');
    }
    if (existing.type !== plugin.type) fail('plugin_type_changed');
    const comparison = compareVersion(plugin.manifest.version, existing.manifest.version);
    if (comparison === null || comparison <= 0) fail('plugin_not_newer');
  }

  const installed = installedPackages(paths);
  if (!existing && installed.length >= LIMITS.maxInstalledPlugins) fail('too_many_plugins');
  findReplaceConflict(plugin, installed);
  const { target } = assertInstallPaths(paths, id);
  if (existing && !existingDirectory(target.pluginDir)) fail('plugin_deployment_invalid');

  deployPackage(paths, plugin, existing);
  return {
    ...pluginSummary(plugin, { valid: false }, readFeatureSwitch(paths)),
    source: 'local',
    trusted: false,
    warning: 'local_zip_untrusted',
  };
}

function requireInstalledPlugin(paths, id) {
  const plugin = readInstalledPackage(paths, id);
  if (!deploymentMatches(paths, plugin)) fail('plugin_deployment_invalid');
  return plugin;
}

function buildGrant(plugin, selections, settings, epoch = randomUUID()) {
  const level = plugin.manifest.level;
  return {
    enabled: true,
    level,
    fullAccess: level === 4,
    nodeFullConfirmed: level === 4,
    chatConfirmed: level === 3
      && selections.approvedProviders.some(name => CHAT_DATA_PROVIDERS.includes(name)),
    approvedDataAccess: selections.approvedDataAccess.slice(),
    epoch,
    packageHash: plugin.packageHash,
    manifestHash: plugin.manifestHash,
    entryHash: plugin.entryHash,
    approvedCalls: selections.approvedCalls.slice(),
    approvedProviders: selections.approvedProviders.slice(),
    settings,
  };
}

function enablePlugin(request, context) {
  const { paths } = context;
  if (!readFeatureSwitch(paths)) fail('plugins_disabled');
  const id = normalizeId(request.id);
  const plugin = requireInstalledPlugin(paths, id);
  if (plugin.type === 'theme') fail('theme_activation_unsupported');
  if (plugin.manifest.level === 4 && request.fullAccessApproved !== true) {
    fail('permission_confirmation_required');
  }

  const selections = selectedApprovals(request, plugin.manifest);
  if (plugin.manifest.level === 3
    && selections.providers.some(name => CHAT_DATA_PROVIDERS.includes(name))
    && request.chatAccessApproved !== true) {
    fail('chat_confirmation_required');
  }

  const settings = readSettingsFile(paths, id, plugin.manifest).value;
  const grant = buildGrant(plugin, {
    approvedProviders: selections.providers,
    approvedCalls: selections.calls,
    approvedDataAccess: selections.dataAccess,
  }, settings);
  if (!grantMatches(plugin, grant)) fail('invalid_permission_selection');
  const target = pluginPaths(paths, id);
  writeAtomic(target.grant, Buffer.from(JSON.stringify(grant)), 0o600);
  return pluginSummary(plugin, { valid: true, normalized: grantMatches(plugin, grant) }, true);
}

function disablePlugin(request, context) {
  const id = normalizeId(request.id);
  const target = pluginPaths(context.paths, id);
  const pluginExists = lstatMaybe(target.pluginDir);
  if (pluginExists) assertDirectoryStat(pluginExists);
  unlinkRegularIfExists(target.grant);
  return { id, enabled: false };
}

function uninstallPlugin(request, context) {
  const { paths } = context;
  const id = normalizeId(request.id);
  const target = pluginPaths(paths, id);
  const pluginStat = lstatMaybe(target.pluginDir);
  if (pluginStat) assertDirectoryStat(pluginStat);
  const dataStat = lstatMaybe(target.dataDir);
  if (dataStat) assertDirectoryStat(dataStat);
  const files = [target.grant, target.settings, target.manifest, ...Object.values(target.entries), target.archive];
  const existed = files.some(filename => Boolean(lstatMaybe(filename)));
  for (const filename of files) assertFileTarget(filename);
  for (const filename of files) unlinkRegularIfExists(filename);
  let dataPreserved = false;
  if (dataStat) {
    try { fs.rmdirSync(target.dataDir); } catch { dataPreserved = true; }
  }
  if (pluginStat) {
    try { fs.rmdirSync(target.pluginDir); } catch { /* Unknown files are user data and stay. */ }
  }
  return { id, removed: Boolean(pluginStat || existed), dataPreserved };
}

function cloneJson(value) {
  return JSON.parse(JSON.stringify(value));
}

function redactValue(value, schema, fieldPath, redactedFields) {
  if (!isObject(value)) return cloneJson(value);
  const result = {};
  const properties = isObject(schema?.properties) ? schema.properties : {};
  for (const [key, item] of Object.entries(value)) {
    const childSchema = own(properties, key) ? properties[key] : null;
    const childPath = fieldPath ? `${fieldPath}.${key}` : key;
    if (childSchema?.type === 'string' && childSchema.format === 'secret' && typeof item === 'string') {
      defineDataProperty(result, key, REDACTED_VALUE);
      redactedFields.push(childPath);
    } else if (childSchema?.type === 'object' && isObject(item)) {
      defineDataProperty(result, key, redactValue(item, childSchema, childPath, redactedFields));
    } else {
      defineDataProperty(result, key, cloneJson(item));
    }
  }
  return result;
}

function restoreRedactedValue(candidate, schema, previous, fieldPath) {
  if (!isObject(candidate)) return candidate;
  const result = {};
  const properties = isObject(schema?.properties) ? schema.properties : {};
  for (const [key, item] of Object.entries(candidate)) {
    const childSchema = own(properties, key) ? properties[key] : null;
    const childPath = fieldPath ? `${fieldPath}.${key}` : key;
    if (childSchema?.type === 'string' && childSchema.format === 'secret' && item === REDACTED_VALUE) {
      if (!isObject(previous) || !own(previous, key)) {
        throw new PluginManagerError('invalid_settings', `A previous secret is missing at ${childPath}.`);
      }
      defineDataProperty(result, key, previous[key]);
    } else if (childSchema?.type === 'object' && isObject(item)) {
      defineDataProperty(result, key, restoreRedactedValue(item, childSchema, previous?.[key], childPath));
    } else {
      defineDataProperty(result, key, cloneJson(item));
    }
  }
  return result;
}

function settingsFromRequest(request) {
  const hasObject = own(request, 'settings');
  const hasJson = own(request, 'settingsJson');
  if (hasObject === hasJson) fail('invalid_request');
  if (hasObject) {
    if (!isObject(request.settings)) fail('invalid_settings');
    let size;
    try {
      size = Buffer.byteLength(JSON.stringify(request.settings));
    } catch {
      fail('invalid_settings');
    }
    if (size > LIMITS.maxSettingsBytes) fail('settings_too_large');
    return cloneJson(request.settings);
  }
  if (typeof request.settingsJson !== 'string') fail('invalid_settings');
  const raw = Buffer.from(request.settingsJson);
  if (raw.length > LIMITS.maxSettingsBytes) fail('settings_too_large');
  let value;
  try {
    value = parseStrict(raw);
  } catch {
    fail('invalid_settings');
  }
  if (!isObject(value)) fail('invalid_settings');
  if (Buffer.byteLength(JSON.stringify(value)) > LIMITS.maxSettingsBytes) fail('settings_too_large');
  return value;
}

function settingsResult(value, manifest) {
  const fields = [];
  return {
    settings: redactValue(value, manifest.settingsSchema, '', fields),
    redactedFields: fields,
  };
}

function canonicalGrantFrom(grant, settings) {
  return {
    enabled: true,
    level: grant.level,
    fullAccess: grant.fullAccess,
    nodeFullConfirmed: grant.nodeFullConfirmed,
    chatConfirmed: grant.chatConfirmed,
    approvedDataAccess: grant.approvedDataAccess.slice(),
    epoch: grant.epoch,
    packageHash: grant.packageHash,
    manifestHash: grant.manifestHash,
    entryHash: grant.entryHash,
    approvedCalls: grant.approvedCalls.slice(),
    approvedProviders: grant.approvedProviders.slice(),
    settings,
  };
}

function saveSettingsTransaction(paths, id, previousSettings, nextSettings, nextGrant) {
  const target = pluginPaths(paths, id);
  let settingsStage;
  let grantStage;
  try {
    settingsStage = stageBytes(target.settings, nextSettings, 0o600);
    grantStage = stageBytes(target.grant, nextGrant, 0o600);
  } catch {
    for (const temporary of [settingsStage, grantStage]) {
      if (temporary) try { fs.unlinkSync(temporary); } catch { /* ignore */ }
    }
    fail('settings_write_failed');
  }

  let replacedSettings = false;
  try {
    assertFileTarget(target.settings);
    assertFileTarget(target.grant);
    fs.renameSync(settingsStage, target.settings);
    replacedSettings = true;
    fs.renameSync(grantStage, target.grant);
  } catch {
    for (const temporary of [settingsStage, grantStage]) {
      try { fs.unlinkSync(temporary); } catch { /* ignore */ }
    }
    let restored = false;
    if (replacedSettings) {
      try {
        if (previousSettings === null) unlinkRegularIfExists(target.settings);
        else writeAtomic(target.settings, previousSettings, 0o600);
        restored = true;
      } catch { /* If rollback cannot be proven, revoke below. */ }
    } else {
      restored = true;
    }
    if (!restored) {
      try { unlinkRegularIfExists(target.grant, { bestEffort: true }); } catch { /* fail closed */ }
    }
    fail('settings_write_failed');
  }
}

function writeSettings(request, context) {
  const { paths } = context;
  const id = normalizeId(request.id);
  const plugin = requireInstalledPlugin(paths, id);
  const previousSettings = readSettingsFile(paths, id, plugin.manifest);
  const requested = settingsFromRequest(request);
  let next;
  try {
    next = restoreRedactedValue(requested, plugin.manifest.settingsSchema, previousSettings.value, '');
    validateSettings(next, plugin.manifest.settingsSchema);
  } catch (failure) {
    if (failure instanceof PluginManagerError && failure.code === 'invalid_settings') throw failure;
    fail('invalid_settings');
  }
  const nextBytes = Buffer.from(JSON.stringify(next));
  if (nextBytes.length > LIMITS.maxSettingsBytes) fail('settings_too_large');

  const grant = inspectGrant(paths, plugin);
  if (grant.valid) {
    const updated = canonicalGrantFrom(grant.value, next);
    if (!grantMatches(plugin, updated)) fail('invalid_permission_selection');
    saveSettingsTransaction(paths, id, previousSettings.raw, nextBytes, Buffer.from(JSON.stringify(updated)));
  } else {
    const target = pluginPaths(paths, id);
    if (grant.exists) unlinkRegularIfExists(target.grant);
    writeAtomic(target.settings, nextBytes, 0o600);
  }
  return settingsResult(next, plugin.manifest);
}

function readSettings(request, context) {
  const { paths } = context;
  const id = normalizeId(request.id);
  const plugin = readInstalledPackage(paths, id);
  const settings = readSettingsFile(paths, id, plugin.manifest);
  return settingsResult(settings.value, plugin.manifest);
}

function prepareToolRun(request, context) {
  const { paths } = context;
  if (!readFeatureSwitch(paths)) fail('plugins_disabled');
  const id = normalizeId(request.id);
  const plugin = requireInstalledPlugin(paths, id);
  const grant = inspectGrant(paths, plugin);
  if (!grant.valid) fail('plugin_not_enabled');
  if (!grant.normalized.approvedProviders.includes('tool.run@1')) fail('capability_not_approved');
  const input = request.input === undefined ? null : request.input;
  let serialized;
  try {
    serialized = JSON.stringify(input);
  } catch {
    fail('invalid_invocation_input');
  }
  if (typeof serialized !== 'string') fail('invalid_invocation_input');
  if (Buffer.byteLength(serialized) > LIMITS.maxInvocationBytes) fail('invocation_too_large');
  return {
    method: 'POST',
    path: '/api/plugins/run',
    body: { id, capability: 'tool.run@1', input: JSON.parse(serialized) },
  };
}

const MARKET_OPERATIONS = new Set([
  'market.install',
  'market-install',
  'marketinstall',
  'install-market',
  'installmarket',
]);

function normalizeOperation(operation) {
  const value = String(operation || '').trim().toLowerCase();
  const aliases = {
    'install-local': 'install',
    local_install: 'install',
    'settings.get': 'settings.read',
    'settings.set': 'settings.write',
    'prepare-tool-run': 'prepare-tool-run',
    preparetoolrun: 'prepare-tool-run',
  };
  return own(aliases, value) ? aliases[value] : value;
}

function dispatch(request, context) {
  if (!isObject(request)) fail('invalid_request');
  const operation = normalizeOperation(request.operation || request.op);
  if (!operation) fail('invalid_request');
  if (MARKET_OPERATIONS.has(operation)) fail('market_install_unsupported');
  switch (operation) {
    case 'list':
      return listPlugins(context);
    case 'install':
      return installLocal(request, context);
    case 'uninstall':
      return uninstallPlugin(request, context);
    case 'enable':
      return enablePlugin(request, context);
    case 'disable':
      return disablePlugin(request, context);
    case 'settings.read':
      return readSettings(request, context);
    case 'settings.write':
      return writeSettings(request, context);
    case 'prepare-tool-run':
      return prepareToolRun(request, context);
    default:
      fail('unsupported_operation');
  }
}

function parseRequestInput(input) {
  if (Buffer.isBuffer(input)) {
    if (input.length > MAX_REQUEST_BYTES) fail('invalid_request');
    input = input.toString('utf8');
  }
  if (isObject(input)) {
    try {
      return cloneJson(input);
    } catch {
      fail('invalid_request');
    }
  }
  if (typeof input !== 'string') fail('invalid_request');
  if (Buffer.byteLength(input) > MAX_REQUEST_BYTES) fail('invalid_request');
  try {
    const value = JSON.parse(input);
    if (!isObject(value)) fail('invalid_request');
    return value;
  } catch (failure) {
    if (failure instanceof PluginManagerError) throw failure;
    fail('invalid_request');
  }
}

function publicFailure(failure) {
  const safe = failure instanceof PluginManagerError ? failure : new PluginManagerError('internal_error');
  return {
    ok: false,
    error: {
      code: safe.code,
      message: ERROR_MESSAGES[safe.code] || ERROR_MESSAGES.internal_error,
    },
  };
}

function handleRequest(input, options = {}) {
  try {
    const request = parseRequestInput(input);
    const context = {
      env: options.env || process.env,
      paths: resolvePluginPaths(options.env || process.env),
    };
    return { ok: true, result: dispatch(request, context) };
  } catch (failure) {
    return publicFailure(failure);
  }
}

function createPluginManager(options = {}) {
  const env = options.env || process.env;
  const context = { env, paths: resolvePluginPaths(env) };
  return {
    paths: context.paths,
    request: input => {
      try {
        return { ok: true, result: dispatch(parseRequestInput(input), context) };
      } catch (failure) {
        return publicFailure(failure);
      }
    },
  };
}

function main() {
  const chunks = [];
  let size = 0;
  let exceeded = false;
  let responded = false;
  const respond = value => {
    if (responded) return;
    responded = true;
    try {
      process.stdout.write(JSON.stringify(value) + '\n');
    } catch { /* stdout may already be closed. */ }
  };
  process.stdin.on('data', chunk => {
    if (responded) return;
    size += chunk.length;
    if (size > MAX_REQUEST_BYTES) {
      exceeded = true;
      chunks.length = 0;
      return;
    }
    if (!exceeded) chunks.push(chunk);
  });
  process.stdin.on('end', () => {
    if (responded) return;
    if (exceeded) {
      respond(publicFailure(new PluginManagerError('invalid_request')));
      return;
    }
    respond(handleRequest(Buffer.concat(chunks)));
  });
  process.stdin.on('error', () => {
    respond(publicFailure(new PluginManagerError('invalid_request')));
  });
}

if (require.main === module) main();

module.exports = {
  PluginManagerError,
  REDACTED_VALUE,
  ERROR_MESSAGES,
  resolvePluginPaths,
  validatePackageBytes,
  handleRequest,
  createPluginManager,
};
