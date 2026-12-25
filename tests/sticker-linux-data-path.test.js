'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const stickers = require('../src/adapters/stickers');

test('external data home owns the default library, categories and uploaded files', t => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-sticker-data-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const installation = path.join(root, 'installation');
  const dataDir = path.join(root, 'persistent');
  const config = { root: installation, paths: { dataDir }, features: { stickers: true } };
  const gif = 'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7';
  const [uploaded] = stickers.upload(config, installation, 'happy', [{ name: 'manual.gif', data: gif }]);
  stickers.writeExtraCategories(config, installation, [{ label: 'Test', chance: 0.2 }]);
  assert.equal(stickers.stickerDir(config, installation), path.join(dataDir, 'stickers'));
  assert.ok(fs.existsSync(path.join(dataDir, 'stickers', stickers.EMOTIONS.happy, uploaded.name)));
  assert.ok(fs.existsSync(path.join(dataDir, 'sticker-categories.json')));
  assert.equal(fs.existsSync(installation), false);
  assert.equal(stickers.upload(config, installation, 'happy', [{ name: 'manual.gif', data: gif }])[0].name, uploaded.name);
});

test('relative data paths use the runtime home while explicit custom paths retain their meaning', () => {
  const root = path.resolve('installation');
  const dataDir = path.resolve('persistent');
  const config = { root, paths: { dataDir }, sticker: { dir: 'data/custom-stickers' } };
  assert.equal(stickers.stickerDir(config, root), path.join(dataDir, 'custom-stickers'));
  config.sticker.dir = 'custom-library';
  assert.equal(stickers.stickerDir(config, root), path.join(root, 'custom-library'));
});

test('native Linux data home keeps the same sticker layout as Docker volumes', () => {
  const root = path.resolve('read-only-installation');
  const nativeData = path.resolve('native-data-volume');
  const config = {
    root,
    env: { WHALE_DATA_HOME: nativeData },
    sticker: { dir: 'data/custom-linux-stickers' },
  };
  assert.equal(
    stickers.stickerDir(config, root),
    path.join(nativeData, 'custom-linux-stickers'),
  );
  config.sticker.dir = 'data/stickers';
  assert.equal(stickers.stickerDir(config, root), path.join(nativeData, 'stickers'));
});
