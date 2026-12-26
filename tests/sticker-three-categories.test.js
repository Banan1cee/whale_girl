'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const stickers = require('../src/adapters/stickers');
const { startServer } = require('../server');
const GIF = Buffer.from('R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==', 'base64');
function fixture(t, on = true) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-3cat-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true, maxRetries: 8, retryDelay: 80 }));
  const cfg = { root, features: { stickers: on }, sticker: { mode: 'category', dir: 'data/stickers', chances: { cute: 1, angry: 1, other: 1 } } };
  const dir = path.join(root, 'data/stickers');
  function put(rel, bytes = GIF) { const file = path.join(dir, rel); fs.mkdirSync(path.dirname(file), { recursive: true }); fs.writeFileSync(file, bytes); return file; }
  return { root, cfg, dir, put };
}

test('内置分类白名单固定，旧key可读但原型属性不被接受', () => {
  for (const [key, label] of Object.entries(stickers.EMOTIONS)) {
    assert.equal(stickers.normalizeEmotion(key), key);
    assert.equal(stickers.normalizeEmotion(label), '');
  }
  for (const key of ['constructor', '__proto__', 'toString', 'valueOf', '', 'other/../../', undefined, {}, 1]) {
    assert.equal(stickers.hasEmotion(key), false, String(key));
  }
  assert.equal(stickers.normalizeEmotion('happy'), 'happy');
  assert.equal(stickers.normalizeEmotion('other'), 'happy', '旧的 other 并入开心');
  assert.equal(stickers.normalizeEmotion('meh'), 'happy');
  assert.equal(stickers.normalizeEmotion('cute'), 'cute');
});

test('迁移无覆盖、字节不变、可重复执行；相同内容去重，不同同名重命名', (t) => {
  const { cfg, root, dir, put } = fixture(t);
  put('其他/same.gif', Buffer.from('canonical'));
  put('开心/same.gif', Buffer.from('happy'));
  put('happy/same.gif', Buffer.from('english'));
  put('嫌弃/same.gif', Buffer.from('happy'));
  put('撒娇/c.gif', Buffer.from('cute'));
  put('angry/a.gif', Buffer.from('angry'));
  put('通用/g.gif', Buffer.from('generic'));
  put('root.gif', Buffer.from('root'));
  const report = stickers.migrateLegacy(cfg, root);
  assert.deepEqual(report.errors, []);
  assert.equal(report.moved, 6); assert.equal(report.deduplicated, 1);
  assert.equal(report.rootImages, 1, '根目录那张要单独计数');
  assert.equal(fs.readFileSync(path.join(dir, '开心/same.gif'), 'utf8'), 'happy');
  const bytes = stickers.categoryImages(dir, 'happy').map((file) => fs.readFileSync(file, 'utf8')).sort();
  assert.deepEqual(bytes, ['canonical', 'happy', 'english', 'generic', 'root'].sort());
  assert.equal(stickers.categoryImages(dir, 'cute').length, 1);
  assert.equal(stickers.categoryImages(dir, 'angry').length, 1);
  assert.deepEqual(stickers.migrateLegacy(cfg, root), { moved: 0, deduplicated: 0, rootImages: 0, errors: [] });
});

test('迁移失败保留旧图，带相对ID仍能预览；未知文件不被清理', (t) => {
  const { cfg, root, dir, put } = fixture(t);
  const src = put('其他/source.gif'); put('开心/readme.txt', Buffer.from('keep me'));
  // 让 rename 走不通（跨卷），并且复制也失败 → 必须留着原图并报错
  const rename = t.mock.method(fs, 'renameSync', () => {
    const err = new Error('simulated cross-volume'); err.code = 'EXDEV'; throw err;
  });
  const copy = t.mock.method(fs, 'copyFileSync', () => { throw new Error('simulated copy failure'); });
  const report = stickers.migrateLegacy(cfg, root);
  assert.ok(report.errors.length);
  assert.equal(fs.existsSync(src), true);
  assert.equal(stickers.resolveImage(dir, 'happy', '其他/source.gif'), src);
  assert.equal(fs.readFileSync(path.join(dir, '开心/readme.txt'), 'utf8'), 'keep me');
  copy.mock.restore();
  rename.mock.restore();
  assert.deepEqual(stickers.migrateLegacy(cfg, root).errors, []);
  assert.equal(fs.existsSync(src), false);
  assert.equal(fs.existsSync(path.join(dir, '开心/source.gif')), true);
  assert.equal(fs.existsSync(path.join(dir, '开心/readme.txt')), true);
});

test('旧同名文件使用相对id精确解析，basename歧义拒绝而不是误删', (t) => {
  const { dir, put } = fixture(t);
  const old = put('开心/same.gif', Buffer.from('old'));
  const fresh = put('其他/same.gif', Buffer.from('fresh'));
  assert.equal(stickers.resolveImage(dir, 'other', 'same.gif'), '');
  assert.equal(stickers.resolveImage(dir, 'other', '开心/same.gif'), old);
  assert.equal(stickers.resolveImage(dir, 'other', '其他/same.gif'), fresh);
  for (const id of ['../same.gif', '其他/../same.gif', '其他\\same.gif', '/same.gif', '其他//same.gif', '其他/text.txt']) {
    assert.equal(stickers.resolveImage(dir, 'other', id), '', id);
  }
  assert.equal(stickers.resolveImage(dir, 'cute', '其他/same.gif'), '');
});

test('祖先junction不被迁移/上传/预览跟随，外部文件不被修改', (t) => {
  const { root, cfg } = fixture(t);
  const outside = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-3cat-external-'));
  t.after(() => fs.rmSync(outside, { recursive: true, force: true, maxRetries: 8, retryDelay: 80 }));
  fs.mkdirSync(path.join(outside, 'stickers/其他'), { recursive: true });
  const external = path.join(outside, 'stickers/其他/x.gif'); fs.writeFileSync(external, GIF);
  try { fs.symlinkSync(outside, path.join(root, 'data'), process.platform === 'win32' ? 'junction' : 'dir'); }
  catch (err) { if (['EPERM', 'EACCES'].includes(err.code)) { t.skip('缺少链接权限'); return; } throw err; }
  const dir = stickers.stickerDir(cfg, root);
  assert.equal(stickers.regularFile(path.join(dir, '其他/x.gif'), dir), false);
  assert.equal(stickers.resolveImage(dir, 'other', '其他/x.gif'), '');
  assert.throws(() => stickers.upload(cfg, root, 'other', [{name:'u.gif', data:GIF.toString('base64')}]));
  assert.ok(stickers.migrateLegacy(cfg, root).errors.length);
  assert.deepEqual(fs.readFileSync(external), GIF);
});

test('HTTP三类旧图迁移、预览字节与删除对象一致；不改主人/设置', async (t) => {
  const { root, put } = fixture(t, false);
  put('开心/same.gif', Buffer.concat([GIF, Buffer.from('different')])); put('其他/same.gif', Buffer.from(GIF));
  put('撒娇/c.gif'); put('angry/a.gif');
  const config = JSON.stringify({server:{port:0,openBrowser:false},watchConfig:false,features:{stickers:true}, persona:{name:'测试名字',ownerName:'测试主人'}, sticker:{chances:{other:0.45,cute:0.2,angry:0.3}}});
  fs.writeFileSync(path.join(root, 'config.json'), config);
  fs.mkdirSync(path.join(root, 'data'), { recursive:true }); fs.writeFileSync(path.join(root, 'data/settings.json'), '{}');
  const inst = await startServer({root,env:{WHALE_LOG_FILE:'',WHALE_TEST_NO_SHELL:'1'},port:0,openBrowser:false}); t.after(() => inst.close());
  const get = (r) => fetch(inst.url + r);
  // 迁移现在放在 listen 之后（startMaintenance）：等它跑完再看结果
  for (let i = 0; i < 200; i++) {
    const q = await (await get('/api/stickers/status?queueOnly=1')).json();
    if (q.maintenance && q.maintenance.phase === 'done') break;
    await new Promise((r) => setTimeout(r, 25));
  }
  const status = await (await get('/api/stickers/status')).json();
  assert.deepEqual(status.emotions.map((e) => e.key), Object.keys(stickers.EMOTIONS));
  const other = status.emotions.find((e) => e.key === 'happy');
  assert.equal(other.count, 2);
  assert.equal(new Set(other.items.map((i) => i.id)).size, 2);
  const victim = other.items.find((i) => i.name.includes('迁移'));
  const response = await get('/api/stickers/image?emotion=other&name=' + encodeURIComponent(victim.id));
  assert.equal(response.status,200); assert.deepEqual(Buffer.from(await response.arrayBuffer()), GIF);
  const del = await fetch(inst.url+'/api/stickers/delete',{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({emotion:'other',name:victim.id})});
  assert.equal(del.status,200);
  assert.equal((await (await get('/api/stickers/status')).json()).emotions.find((e) => e.key==='happy').count,1);
  for (const name of ['../same.gif','其他/../same.gif']) assert.equal((await get('/api/stickers/image?emotion=other&name='+encodeURIComponent(name))).status,404);
  assert.equal((await get('/api/stickers/image?emotion=constructor&name=same.gif')).status,404);
  assert.equal(fs.readFileSync(path.join(root,'config.json'),'utf8'),config);
  assert.equal(fs.readFileSync(path.join(root,'data/settings.json'),'utf8'),'{}');
});
