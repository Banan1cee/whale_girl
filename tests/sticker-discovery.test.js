'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const stickers = require('../src/adapters/stickers');

const GIF = Buffer.from('R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==', 'base64');

function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-discover-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true, maxRetries: 8, retryDelay: 80 }));
  const dir = path.join(root, 'data', 'stickers');
  const put = (rel, bytes = GIF) => {
    const file = path.join(dir, rel);
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, bytes);
    return file;
  };
  fs.mkdirSync(path.join(dir, '傲娇'), { recursive: true });
  fs.writeFileSync(path.join(root, 'config.json'), JSON.stringify({
    server: { port: 0, openBrowser: false },
    watchConfig: false,
    features: { stickers: true },
    sticker: { mode: 'category', dir: 'data/stickers' },
  }), 'utf8');
  const cfg = { root, features: { stickers: true }, sticker: { mode: 'category', dir: 'data/stickers' } };
  return { root, dir, cfg, put };
}


test('目录联接 / 软链不被当成分类', (t) => {
  const { root, dir, cfg } = fixture(t);
  const outside = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-discover-out-'));
  t.after(() => fs.rmSync(outside, { recursive: true, force: true }));
  fs.writeFileSync(path.join(outside, 'a.gif'), GIF);
  try { fs.symlinkSync(outside, path.join(dir, '外面'), process.platform === 'win32' ? 'junction' : 'dir'); }
  catch (err) {
    if (['EPERM', 'EACCES', 'UNKNOWN'].includes(err.code)) { t.skip('无创建链接权限'); return; }
    throw err;
  }
  const { added } = stickers.syncDiscoveredCategories(cfg, root);
  assert.deepEqual(added, [], '链接目录必须被拒');
});
