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
    node: { sha256: hashes['node.exe'] },
    python: { sha256: hashes['python/python.exe'] },
    ffmpeg: { sha256: hashes['ffmpeg/bin/ffmpeg.exe'] },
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

test('只更新逐文件清单也不能沿用旧环境标识，重写后依赖变动可被识别', (t) => {
  const root = fixture(t);
  const readId = () => fs.readFileSync(path.join(root, 'runtime-id.txt'), 'utf8');
  writeInventory(root);
  const original = readId();
  assert.match(original, /^[a-f0-9]{64}$/);
  const dependency = path.join(root, 'python', 'bridge.py');
  fs.writeFileSync(dependency, 'version = 1');
  fs.writeFileSync(path.join(root, 'files.sha256.json'), JSON.stringify(inventory(root)));
  assert.throws(() => verify(root), /运行库标识/);
  writeInventory(root);
  const added = readId();
  assert.notEqual(added, original);
  fs.writeFileSync(dependency, 'version = 2');
  writeInventory(root);
  assert.notEqual(readId(), added);
  fs.unlinkSync(dependency);
  writeInventory(root);
  assert.equal(readId(), original);
  assert.equal(verify(root), 6);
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

test('带 Opus 的运行库不可漏掉解码库或许可', t => {
  const root = fixture(t);
  const file = path.join(root, 'manifest.json');
  const manifest = JSON.parse(fs.readFileSync(file, 'utf8'));
  fs.mkdirSync(path.join(root, 'opus'));
  fs.writeFileSync(path.join(root, 'opus/whale_opus.dll'), 'test');
  manifest.opus = { sha256: inventory(root)['opus/whale_opus.dll'] };
  fs.writeFileSync(file, JSON.stringify(manifest));
  assert.throws(() => writeInventory(root), /Opus/);
  fs.writeFileSync(path.join(root, 'opus/COPYING'), 'license');
  writeInventory(root);
  assert.equal(verify(root), 8);
  fs.writeFileSync(path.join(root, 'opus/whale_opus.dll'), 'different');
  assert.throws(() => writeInventory(root), /Opus/);
});
