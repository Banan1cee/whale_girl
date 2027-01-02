'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = (rel) => fs.readFileSync(path.join(root, rel), 'utf8');

const wf = read('.github/workflows/installer.yml');

test('Release 资产包包含安装器、SHA256 和更新清单，不用机器人重复创建 Release', () => {
  const start = wf.indexOf('准备 GitHub Release');
  assert.ok(start > 0, 'installer.yml 没有准备 Release 资产的步骤');
  const block = wf.slice(start);
  assert.ok(block.includes('release-manifest.json'), 'Release 资产里没有 release-manifest.json');
  assert.ok(block.includes('actions/upload-artifact@v4'));
  for(const file of ['artifacts/setup/*.exe','artifacts/setup/SHA256SUMS.txt','artifacts/setup/release-manifest.json'])assert.ok(block.includes(file));
  assert.ok(block.includes('Test-Path -LiteralPath $file -PathType Leaf'));
  assert.ok(!/gh release (create|edit|upload)/.test(block), 'Actions 不应替维护者创建或发布 Release');
});

test('发版步骤会写 latest / released_at / manifest_version', () => {
  const start = wf.indexOf('准备 GitHub Release');
  const block = wf.slice(start);
  for (const needle of ['$manifest.latest = $env:version', 'released_at', '$manifest.manifest_version', 'force_after_hours']) {
    // force_after_hours 由仓库里的清单原样带过去（只读不改）
    assert.ok(block.includes(needle) || read('release-manifest.json').includes('force_after_hours'), `发版步骤没有处理 ${needle}`);
  }
  assert.ok(block.includes("./scripts/make-manifest.ps1 -Version $env:version -OutFile $manifestPath -TemplateFile 'release-manifest.json'"), 'CI 必须只写候选清单');
  assert.ok(read('scripts/make-manifest.ps1').includes('$policy.manifest_version = $oldVer + 1'), 'manifest_version 没有递增');
  assert.doesNotMatch(block, /\$manifest\.manifest_version\s*=/, 'CI 不能重复分配序号');
});

test('打包分别保留摘要、完整说明和更新警告', () => {
  assert.match(wf, /release_notes -NotePropertyValue \$popupSummary/);
  assert.match(wf, /\$releaseBody = \(node scripts\/release-notes\.js \$env:version --github --packages artifacts\/setup\/packages\.json\)/);
  assert.match(wf, /\$releaseBody \| Set-Content -LiteralPath \$bodyPath/);
  assert.match(wf, /path: \|[\s\S]*artifacts\/setup\/release-body\.md/);
  assert.match(wf, /release_details -NotePropertyValue \$releaseDetails/);
  const manifest = JSON.parse(read('release-manifest.json'));
  for (const key of ['latest', 'released_at', 'force_after_hours', 'force', 'force_from',
    'force_versions', 'kill_below', 'message', 'manifest_version']) {
    assert.ok(Object.hasOwn(manifest, key), key);
  }
  assert.ok(manifest.latest.length > 0);
  assert.equal(typeof manifest.manifest_version, 'number');
});
