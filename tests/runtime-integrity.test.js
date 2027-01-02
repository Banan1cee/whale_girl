'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { inventory, verify, writeInventory } = require('../scripts/runtime-integrity');

function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-runtime-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  for (const rel of ['node.exe', 'python/python.exe', 'python/python312.zip', 'ffmpeg/bin/ffmpeg.exe']) {
    fs.mkdirSync(path.dirname(path.join(root, rel)), { recursive: true });
    fs.writeFileSync(path.join(root, rel), rel);
  }
  const hashes = inventory(root);
  fs.writeFileSync(path.join(root, 'manifest.json'), JSON.stringify({
    node: { version: '1', sha256: hashes['node.exe'] },
    python: { version: '1', sha256: hashes['python/python.exe'] },
    ffmpeg: { version: '1', sha256: hashes['ffmpeg/bin/ffmpeg.exe'] },
  }));
  writeInventory(root);
  return root;
}

test('完整运行库可离线核对，Python 字节码不影响校验', (t) => {
  const root = fixture(t);
  fs.mkdirSync(path.join(root, 'python/__pycache__'));
  fs.writeFileSync(path.join(root, 'python/__pycache__/local.pyc'), 'local path');
  assert.equal(verify(root), 6);
});

test('缺少标准库压缩包时阻止打包', (t) => {
  const root = fixture(t);
  fs.unlinkSync(path.join(root, 'python/python312.zip'));
  assert.throws(() => verify(root), /缺少文件：python\/python312.zip/);
});

test('二进制变化或增加未登记文件时阻止打包', (t) => {
  const root = fixture(t);
  fs.writeFileSync(path.join(root, 'node.exe'), 'changed');
  assert.throws(() => verify(root), /文件校验失败：node.exe/);
  fs.writeFileSync(path.join(root, 'node.exe'), 'node.exe');
  fs.writeFileSync(path.join(root, 'python/unexpected.pyd'), 'extra');
  assert.throws(() => verify(root), /未登记文件：python\/unexpected.pyd/);
});

test('清单与主程序哈希不一致时阻止打包', (t) => {
  const root = fixture(t);
  fs.writeFileSync(path.join(root, 'manifest.json'), '{}');
  fs.writeFileSync(path.join(root, 'files.sha256.json'), JSON.stringify(inventory(root)));
  assert.throws(() => verify(root), /版本清单不匹配：node/);
});

test('WeChatAuto 和超过 10 MiB 的新增依赖不影响精简包', t => {
  const root = fixture(t);
  const id = () => fs.readFileSync(path.join(root, 'runtime-id.txt'), 'utf8');
  const original = id();
  const file = path.join(root, 'manifest.json');
  const manifest = JSON.parse(fs.readFileSync(file));
  manifest.packages = { 'wechatauto-replica': '2' };
  fs.writeFileSync(file, JSON.stringify(manifest));
  const extra = path.join(root, 'python/extra.pyd');
  fs.writeFileSync(extra, Buffer.alloc(11 * 1024 * 1024));
  writeInventory(root);
  assert.equal(id(), original);
  assert.equal(verify(root), 7);
  fs.writeFileSync(extra, 'changed');
  assert.throws(() => verify(root), /文件校验失败/);
});

test('任一核心版本变化都会改变精简包标识', t => {
  const root = fixture(t);
  const file = path.join(root, 'manifest.json');
  const manifest = JSON.parse(fs.readFileSync(file));
  const ids = new Set();
  for (const key of ['node', 'python', 'ffmpeg', null]) {
    const next = structuredClone(manifest);
    if (key) next[key].version = '2';
    fs.writeFileSync(file, JSON.stringify(next));
    writeInventory(root);
    ids.add(fs.readFileSync(path.join(root, 'runtime-id.txt'), 'utf8'));
  }
  assert.equal(ids.size, 4);
});

test('运行库重建时间、体积统计和说明文档不影响精简包兼容性', (t) => {
  const root = fixture(t);
  writeInventory(root);
  const before = fs.readFileSync(path.join(root, 'runtime-id.txt'), 'utf8');
  const file = path.join(root, 'manifest.json');
  const manifest = JSON.parse(fs.readFileSync(file, 'utf8'));
  fs.writeFileSync(file, JSON.stringify({ ...manifest, builtAt: 'another time', sizes: { pythonMB: 1 } }));
  fs.writeFileSync(path.join(root, 'README.md'), '说明');
  writeInventory(root);
  assert.equal(fs.readFileSync(path.join(root, 'runtime-id.txt'), 'utf8'), before);
  assert.equal(verify(root), 7);
});

test('本地准备运行库命中旧缓存时，跳过构建前仍须验证标识和文件清单', () => {
  const script = fs.readFileSync(path.join(__dirname, '../scripts/build-runtime.ps1'), 'utf8');
  const cached = script.slice(script.indexOf('if (-not $Force -and'), script.indexOf('0/6 准备目录'));
  assert.match(cached, /runtime-integrity\.js'\)\s+if \(\$LASTEXITCODE -eq 0\) \{[\s\S]*?exit 0/);
  assert.doesNotMatch(cached, /--write/);
});

test('精简包仅包含上一正式版之后的差异，未变化时不写入运行库', () => {
  const { slimInclude } = require('../scripts/slim-runtime');
  const wx = 'python/Lib/site-packages/wechatauto/__init__.py';
  const before = JSON.stringify({ 'node.exe': 'same', [wx]: 'old', 'old.py': 'old' });
  const after = JSON.stringify({ 'node.exe': 'same', [wx]: 'new', 'new.pyd': 'new' });
  assert.doesNotMatch(slimInclude(before, before), /Source:|Type: files/);
  const delta = slimInclude(before, after);
  assert.match(delta, /Type: files; Name: "\{app\}\\runtime\\old.py"/);
  assert.match(delta, /wechatauto\\__init__\.py/);
  assert.match(delta, /new\.pyd/);
  assert.match(delta, /files\.sha256\.json/);
  assert.doesNotMatch(delta, /node\.exe/);
  assert.throws(() => slimInclude(before, '{"../outside":"x"}'), /非法/);
});
