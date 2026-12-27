'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const workflow = name => fs.readFileSync(path.join(__dirname, '..', '.github', 'workflows', name + '.yml'), 'utf8');
const tests = workflow('tests');
const installer = workflow('installer');

test('测试分支的 push 和 PR 复用三组回归，只有通过汇总的 push 才能出内测包', () => {
  for (const event of ['push', 'pull_request']) {
    assert.ok(tests.includes(event + ":\n    branches: [main, 'test/4.9.2-pr53']"));
  }
  const job = tests.split('\n  preview:')[1];
  assert.ok(job);
  assert.match(job, /needs: gate\s+if: github\.event_name == 'push' && github\.ref == 'refs\/heads\/test\/4\.9\.2-pr53'/);
  assert.match(job, /uses: \.\/\.github\/workflows\/installer\.yml/);
  assert.doesNotMatch(job, /secrets:|: write|always\(\)/);
  assert.match(installer, /on:\n  workflow_call:/);
  assert.doesNotMatch(installer, /contents: write/);
});

test('测试安装包按提交区分，烟测和校验通过后仅上传完整安装包及其校验值', () => {
  const stage = installer.indexOf('- name: 整理 Windows 内测包');
  const upload = installer.indexOf('- name: 上传 Windows 内测包');
  assert.ok(stage > installer.indexOf('- name: 产物摘要与校验值') && upload > stage);
  const preview = installer.slice(stage, installer.indexOf('- name: 上传安装包', upload));
  assert.match(preview, /GITHUB_SHA\.Substring/);
  assert.match(preview, /-preview-/);
  assert.match(preview, /Get-FileHash .* -Algorithm SHA256/);
  assert.match(preview, /path: artifacts\/preview\//);
  assert.doesNotMatch(preview, /slim\.exe|release-manifest|secrets\.|gh release/);
  assert.match(installer, /- name: 上传安装包\s+if: github\.event_name != 'pull_request' && env\.PREVIEW != 'true'/);
  assert.match(installer, /- name: 准备 GitHub Release 资产.+\s+if: github\.ref_type == 'tag'/);
});

test('内测禁用签名凭据，正式构建继续检查签名', () => {
  assert.ok(installer.includes("PREVIEW: ${{ startsWith(github.ref, 'refs/heads/test/') }}"));
  assert.ok(installer.includes("SIGNING_MODE: ${{ !startsWith(github.ref, 'refs/heads/test/') && vars.SIGNING_MODE || '' }}"));
  const pfx = installer.split(/^      - name:/m).filter(step => step.includes('secrets.WINDOWS_SIGNING_PFX'));
  assert.equal(pfx.length, 2);
  for (const step of pfx) assert.match(step, /if: env\.SIGNING_MODE != 'signpath' && env\.PREVIEW != 'true'/);
});
