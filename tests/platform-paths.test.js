'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { resolveRuntimePaths } = require('../src/infra/platform');

test('WHALE_CONFIG_HOME 和 WHALE_DATA_HOME 覆盖默认目录', () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-paths-'));
  const config = path.join(root, 'cfg');
  const data = path.join(root, 'data-home');
  const paths = resolveRuntimePaths(path.join(root, 'app'), {
    WHALE_CONFIG_HOME: config,
    WHALE_DATA_HOME: data,
  });
  assert.equal(paths.configFile, path.join(config, 'config.json'));
  assert.equal(paths.dataDir, data);
  assert.equal(paths.storeFile, path.join(data, 'store.json'));
  assert.equal(paths.logFile, path.join(data, 'whale.log'));
});

test('未覆盖时源码目录仍使用 root/data', () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-paths-src-'));
  const paths = resolveRuntimePaths(root, {});
  if (process.platform === 'linux') {
    assert.equal(paths.dataDir, path.join(root, 'data'));
    assert.equal(paths.configFile, path.join(root, 'data', 'config.json'));
  }
});
