'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const path = require('node:path');
const inv = require('../scripts/test-inventory.js');

const ROOT = path.resolve(__dirname, '..');
const inventory = inv.collect(ROOT);

test('CI 清单发现 Node、Python 和发布自检入口', () => {
  const globs = inventory.globs.map((g) => `${g.dir}/${g.pattern}`);
  assert.ok(globs.includes('tests/*.test.js'), `没认出 npm test 的 glob：${globs.join(' , ')}`);
  assert.ok(globs.includes('tests/test_*.py'), `没认出 unittest discover 的 pattern：${globs.join(' , ')}`);
  assert.deepEqual([...inventory.projects], []);
  assert.ok(inventory.scripts.has('scripts/release-check.js'), '漏了出包自检');
});

test('历史项目仍存在，但已经退出默认 CI', () => {
  for (const ref of ['tests/launcher/Checks', 'tests/voice-send/VbCableChecks.cs']) {
    assert.equal(inv.resolveRef(ref, inventory, ROOT).ok, false, ref);
  }
});

test('CI 仍发现现行 Node 与 Python 实现的回归文件', () => {
  for (const ref of ['tests/announcements.test.js', 'tests/config-path.test.js', 'tests/test_voice_media.py']) {
    const r = inv.resolveRef(ref, inventory, ROOT);
    assert.equal(r.ok, true, `${ref}：${r.reason}`);
  }
});

test('存在但 CI 不会跑的文件必须判红，否则就是幽灵引用', () => {
  const helper = inv.resolveRef('tests/helpers/bridge-source.js', inventory, ROOT);
  assert.equal(helper.ok, false, 'tests/helpers/bridge-source.js 不是测试入口，不该通过');
  assert.match(helper.reason, /不是 CI 会执行的测试入口/);
  assert.equal(inv.resolveRef('tests/不存在.test.js', inventory, ROOT).ok, false, '不存在的路径不该通过');
  assert.equal(inv.resolveRef('docs/BUGS.md', inventory, ROOT).ok, false, 'tests/ 和 scripts/ 之外的路径不该通过');
});

test('扫描工作流只看 run 块：注释里的命令和 name 字段不算入口', () => {
  const lines = inv.runCommandLines(
    [
      '      - name: 说明文字',
      '        # run: node scripts/not-real.js',
      '        run: |',
      '          npm test',
      '          ./scripts/test-launcher.ps1',
      '        with:',
      '          path: tests/whatever.test.js',
    ].join('\n')
  );
  assert.deepEqual(lines.map((l) => l.trim()), ['npm test', './scripts/test-launcher.ps1']);
});
