'use strict';
// 表情包图库的扫描缓存与缩略图路径解析：改坏这两处会退化成「每个请求全库重扫」。
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const stickers = require('../src/adapters/stickers');

const GIF = Buffer.from('R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==', 'base64');

function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-scan-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true, maxRetries: 8, retryDelay: 80 }));
  const cfg = { root, features: { stickers: true }, sticker: { dir: 'data/stickers' } };
  const dir = stickers.stickerDir(cfg, root);
  fs.mkdirSync(dir, { recursive: true });
  function put(rel, bytes = GIF) {
    const file = path.join(dir, rel);
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, bytes);
    return file;
  }
  stickers.clearScanCache();
  return { root, cfg, dir, put };
}

/** 让目录 mtime 真的走过去：同一毫秒内改目录，Windows 上看不出区别。 */

/** 数一数某个 fs 调用被用了几次，测完恢复原函数。 */

test('目录级校验没有放松安全边界：软链逃逸仍然列不出来', (t) => {
  const { dir, put } = fixture(t);
  const outsideDir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-outside-'));
  t.after(() => fs.rmSync(outsideDir, { recursive: true, force: true }));
  const outside = path.join(outsideDir, 'secret.gif');
  fs.writeFileSync(outside, Buffer.from('not-in-library'));
  put('傲娇/real.gif');
  let madeSomething = false;
  try { fs.symlinkSync(outside, path.join(dir, '傲娇/link.gif'), 'file'); madeSomething = true; }
  catch (err) { if (!['EPERM', 'EACCES', 'UNKNOWN'].includes(err.code)) throw err; }
  try {
    fs.symlinkSync(outsideDir, path.join(dir, '傲娇/linkdir'), process.platform === 'win32' ? 'junction' : 'dir');
    madeSomething = true;
  } catch (err) { if (!['EPERM', 'EACCES', 'UNKNOWN'].includes(err.code)) throw err; }
  if (!madeSomething) return t.skip('无创建链接权限（Windows 需要开发者模式或管理员）');
  stickers.clearScanCache();
  const files = stickers.categoryImages(dir, 'cute').map((f) => path.basename(f));
  assert.deepEqual(files, ['real.gif'], '软链/目录联接不能被当成表情包列出来');
});

test('缩略图路径解析：两段形态直接拼路径，越权一律拒绝', (t) => {
  const { dir, put } = fixture(t);
  const cute = put('傲娇/a.gif');
  put('炸毛/b.gif');
  put('cat/d.gif');

  assert.equal(stickers.resolveImage(dir, 'cute', '傲娇/a.gif'), cute);
  assert.equal(stickers.resolveImage(dir, 'cute', '傲娇/nothere.gif'), '');
  assert.equal(stickers.resolveImage(dir, 'cute', '炸毛/b.gif'), '', '别的分类目录不能借道');
  assert.equal(stickers.resolveImage(dir, 'angry', '傲娇/a.gif'), '', '分类对不上就不能返回');
  assert.equal(stickers.resolveImage(dir, 'cute', 'cat/d.gif'), '', '自定义分类没登记也不能借道');
  assert.equal(stickers.resolveImage(dir, 'cute', '傲娇/a.svg'), '', '扩展名白名单之外的不能返回');
  assert.equal(stickers.resolveImage(dir, 'cute', '傲娇/../炸毛/b.gif'), '');
  assert.equal(stickers.resolveImage(dir, 'cute', '/etc/passwd'), '');
  assert.equal(stickers.resolveImage(dir, 'cute', '傲娇\\a.gif'), '');
  assert.equal(stickers.resolveImage(dir, 'cute', '傲娇/sub/a.gif'), '');
  assert.equal(stickers.resolveImage(dir, 'cute', ''), '');
  assert.equal(stickers.resolveImage(dir, 'constructor', '傲娇/a.gif'), '');
  // 老调用方按 basename 找的老路还要能用
  assert.equal(stickers.resolveImage(dir, 'cute', 'a.gif'), cute);
});
