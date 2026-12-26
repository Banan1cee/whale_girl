'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const archive = require('../scripts/migrate/archive');

function fixture(t, names, sources = []) {
  const dataDir = fs.mkdtempSync(path.join(os.tmpdir(), 'memory-archive-'));
  t.after(() => fs.rmSync(dataDir, { recursive: true, force: true }));
  const memoryDir = path.join(dataDir, 'memory');
  for (const name of [...names.map((n) => 'memory/' + n), ...sources]) {
    const file = path.join(dataDir, name);
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, Buffer.from('测试 ' + name));
  }
  const outPath = path.join(dataDir, 'backups', archive.archiveName(Date.now()));
  return { dataDir, memoryDir, sources, outPath };
}

test('迁移包：不同大小写、标点及中文路径的文件可回读', (t) => {
  // Windows 默认不允许同目录的 A.json / a.json，以下名字同样会触发两套排序不一致。
  const names = ['Z.json', 'a.json', '_memo.txt', '人物卡/甲.json'];
  const data = fixture(t, names);
  const created = archive.createArchive(data);
  assert.deepEqual(created.manifest.files.map((r) => r.name).sort(), names.map((n) => 'memory/' + n).sort());
  assert.equal(archive.inspectOwnedArchive(data.outPath).owned, true);
  assert.equal(archive.verifyArchive(data.outPath, { readAll: false }).entries, null);
});

test('迁移包：目录前缀及逆序的旧库来源不依赖遍历顺序', (t) => {
  const data = fixture(t, ['chat/part.json', 'chat.json'], ['store.json', 'legacy.json']);
  const created = archive.createArchive(data);
  assert.equal(created.receipt.files, 4);
  assert.equal(archive.verifyArchive(data.outPath).digest, created.sha256);
});

test('迁移包：从经过校验的内容还原原字节，默认拒绝覆盖已有文件', (t) => {
  const data = fixture(t, ['test.json']);
  archive.createArchive(data);
  const details = archive.verifyArchive(data.outPath).entries;
  assert.ok(details.every((item) => item.size > 0 && !Object.hasOwn(item, 'data')));
  const args = { file: data.outPath, targetDir: path.join(data.dataDir, 'recovered') };
  archive.extractArchive(args);
  const restored = path.join(args.targetDir, 'memory', 'test.json');
  assert.deepEqual(fs.readFileSync(restored), fs.readFileSync(path.join(data.memoryDir, 'test.json')));
  assert.throws(() => archive.extractArchive(args), { code: 'restore_target_exists' });
});

for (const key of ['duplicate', 'size', 'sha256']) {
  test('迁移包：清单记录异常时仍拒绝回读 ' + key, (t) => {
    const data = fixture(t, ['a.json', 'b.json']);
    const stringify = JSON.stringify;
    t.mock.method(JSON, 'stringify', (value, ...args) => {
      if (value?.format === archive.ARCHIVE_FORMAT) {
        if (key === 'duplicate') value.files[1] = value.files[0];
        else value.files[1][key] = null;
      }
      return stringify(value, ...args);
    });
    assert.throws(() => archive.createArchive(data), { code: 'archive_invalid' });
    assert.equal(fs.existsSync(data.outPath), false);
    assert.equal(fs.existsSync(archive.receiptFile(data.outPath)), false);
  });
}
