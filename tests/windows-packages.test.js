'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync, spawnSync } = require('node:child_process');
const { windowsPackagePlan } = require('../scripts/windows-packages');
const { report } = require('../scripts/package-report');
const { packageNames, platformFeeds } = require('../scripts/platform-releases');
const { releaseNotes } = require('../scripts/release-notes');
const { version } = require('../package.json');

const runtimeId = 'a'.repeat(64);
const manifest = {
  platform: 'windows', channel: 'stable', tag: 'windows-v4.6.4.1',
  latest: '4.0.0', brand_latest: '4.6.4.1', target: '4.6.4.1', runtime_id: runtimeId,
};
const names = packageNames('windows', version);
const workflow = fs.readFileSync(path.join(__dirname, '../.github/workflows/installer.yml'), 'utf8');
const steps = workflow.split(/^      - name: /m);
const step = title => steps.find(s => s.startsWith(title));

test('精简包比较上次 Windows 正式运行库，跨次版本也可复用，热修也可能需要完整包', () => {
  const plan = (overrides = {}) => windowsPackagePlan({ version: '4.10.0', runtimeId, manifest, ...overrides });
  assert.equal(plan().buildSlim, true);
  assert.equal(plan({ version: '4.6.4.2', runtimeId: 'b'.repeat(64) }).buildSlim, false);
  assert.equal(plan({ preview: true }).buildSlim, false);
  for (const invalid of [
    { runtime_id: undefined }, { runtime_id: 'abc' }, { channel: 'beta' },
    { platform: 'linux' }, { tag: 'windows-v4.7.0' }, { target: '4.7.0' },
  ]) {
    assert.equal(plan({ manifest: { ...manifest, ...invalid } }).buildSlim, false);
  }
  for (const old of ['4.6.4.1', '4.6.4']) assert.equal(plan({ version: old }).buildSlim, false);
  assert.throws(() => plan({ runtimeId: 'abc' }), /标识/);
});

function setup(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'wg-setup-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  fs.writeFileSync(path.join(dir, names.full), 'full');
  return dir;
}

test('单包版只列完整包的实际字节和校验值，发布目录不接受残留精简包', (t) => {
  const dir = setup(t);
  const generate = () => report('windows', dir, [], { buildSlim: false });
  const { windows } = generate();
  assert.deepEqual(Object.keys(windows), ['full']);
  assert.equal(windows.full.bytes, 4);
  assert.deepEqual(JSON.parse(fs.readFileSync(path.join(dir, 'packages.json'))), { windows });
  assert.equal(fs.readFileSync(path.join(dir, 'SHA256SUMS.txt'), 'utf8'), windows.full.sha256 + '  ' + names.full + '\n');
  const feed = platformFeeds([{ tag_name: 'windows-v' + version, published_at: '2027-01-01',
    runtime_id: runtimeId, assets: [
      { name: names.full, size: 4, digest: 'sha256:' + windows.full.sha256 },
      { name: 'SHA256SUMS.txt' }, { name: 'release-manifest.json' },
    ] }]).windows;
  assert.deepEqual(feed.packages, windows);
  assert.equal(feed.runtime_id, runtimeId);
  fs.writeFileSync(path.join(dir, names.slim), 'stale');
  assert.throws(generate, /计划外/);
});

test('双包版缺少任一安装包都不能发布，其他平台继续要求双包', (t) => {
  const dir = setup(t);
  const generate = () => report('windows', dir, [], { buildSlim: true });
  assert.throws(generate, /ENOENT/);
  fs.writeFileSync(path.join(dir, names.slim), 'slim');
  assert.deepEqual(Object.keys(generate().windows), ['full', 'slim']);
  assert.equal(fs.readFileSync(path.join(dir, 'SHA256SUMS.txt'), 'utf8').trim().split('\n').length, 2);
  fs.unlinkSync(path.join(dir, names.full));
  assert.throws(generate, /ENOENT/);
  const docker = packageNames('docker', require('../scripts/versions/docker.json').version);
  fs.writeFileSync(path.join(dir, docker.full), 'full');
  assert.throws(() => report('docker', dir, [], { buildSlim: false }), /ENOENT/);
});

test('仅完整包的发布说明引导覆盖升级，不提示下载不存在的附件', () => {
  const text = '## 4.10.0\n\n### 改进\n\n- 更新运行库。';
  const details = releaseNotes(text, '4.10.0', { buildSlim: false });
  assert.match(details, /立即更新.*自动下载.*完整安装包/);
  assert.match(details, /完整安装包.*原目录/);
  assert.doesNotMatch(details, /精简|-slim/);
  assert.match(releaseNotes(text, '4.10.0', { buildSlim: true }), /-slim/);
});

test('安装流程在编译前决定包型，精简包签名、烟测和候选资产均受同一条件约束', () => {
  const plan = workflow.indexOf('node scripts/windows-packages.js');
  assert.ok(plan > 0 && plan < workflow.indexOf('- name: 编译安装包'));
  for (const title of ['上传未签名精简包', '签精简包', '换上签好名的精简包']) {
    assert.match(step(title), /if: .*env\.BUILD_SLIM == 'true'/);
  }
  for (const [title, command] of [
    ['编译安装包', '--define=Slim=1'], ['签安装包（PFX', '-slim.exe'], ['覆盖升级烟测', '精简覆盖安装'],
    ['产物摘要与校验值', '精简包签名无效'],
  ]) {
    const guarded = step(title).match(/if \(\$env:BUILD_SLIM -eq 'true'\) \{([\s\S]*?)\n          \}/);
    assert.ok(guarded?.[1].includes(command), title);
  }
  assert.match(step('覆盖升级烟测'), /runtime-id\.txt[\s\S]*Invoke-Setup '覆盖安装'[\s\S]*Get-FileHash/);
  assert.doesNotMatch(step('准备 GitHub Release 资产'), /\$packages\.slim\.name/);
});

for (const target of ['4.8.0', '4.10.0']) test(target + ' 实际运行标签步骤，核对发布页、候选清单和校验值', (t) => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'wg-release-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  for (const dir of ['docs', 'runtime', 'scripts', 'artifacts/setup']) {
    fs.mkdirSync(path.join(root, dir), { recursive: true });
  }
  for (const file of ['platform-version.js', 'version-policy.js', 'platform-releases.js',
    'windows-packages.js', 'package-report.js', 'make-manifest.ps1', 'release-notes.js']) {
    fs.copyFileSync(path.join(__dirname, '../scripts', file), path.join(root, 'scripts', file));
  }
  const write = (file, data) => fs.writeFileSync(path.join(root, file), data);
  const read = file => fs.readFileSync(path.join(root, 'artifacts/setup', file), 'utf8');
  const run = title => step(title).split('        run: |\n')[1].replace(/^          /gm, '');
  write('package.json', JSON.stringify({ version: target }));
  if (target === '4.10.0') {
    fs.mkdirSync(path.join(root, 'scripts/release-copy'));
    write('scripts/release-copy/windows-v4.10.0.md', '### 改进\n\n- 发布页短文。');
  }
  write('scripts/release-update-policy.json', '{}');
  write('docs/CHANGELOG.md', '## ' + target + '\n\n### 更新弹窗留言\n\n新年好！\n\n### 改进\n\n- 更新运行库。');
  write('artifacts/setup/whale-girl-' + target + '-setup.exe', 'full');
  write('prepare.ps1', [
    "$ErrorActionPreference = 'Stop'",
    run('按上一 Windows 正式版'),
    'foreach ($line in Get-Content $env:GITHUB_ENV) { $key,$value = $line.Split("=",2); Set-Item "env:$key" $value }',
    'node scripts/package-report.js windows artifacts/setup',
    'if ($LASTEXITCODE) { throw "report failed" }',
    run('准备 GitHub Release 资产'),
  ].join('\n'));
  for (const buildSlim of [false, true]) {
    const id = buildSlim ? runtimeId : 'b'.repeat(64);
    write('release-manifest.json', JSON.stringify({ ...manifest, packages: { slim: { name: 'old.exe' } } }));
    write('runtime/runtime-id.txt', id);
    if (buildSlim) write('artifacts/setup/whale-girl-' + target + '-slim.exe', 'slim');
    const result = spawnSync('pwsh', ['-NoProfile', '-NonInteractive', '-File', 'prepare.ps1'], {
      cwd: root, encoding: 'utf8', timeout: 30000,
      env: { ...process.env, version: target, TAG: 'windows-v' + target, PREVIEW: 'false',
        GITHUB_ENV: path.join(root, 'env-' + buildSlim), GITHUB_STEP_SUMMARY: path.join(root, 'summary') },
    });
    if (result.error?.code === 'ENOENT') return t.skip('实际标签步骤需要 PowerShell 7');
    assert.equal(result.status, 0, result.stderr || result.error?.message);
    const candidate = JSON.parse(read('release-manifest.json'));
    assert.equal(candidate.runtime_id, id);
    assert.deepEqual(candidate.packages, JSON.parse(read('packages.json')).windows);
    assert.equal(candidate.packages.full.name, 'whale-girl-' + target + '-setup.exe');
    assert.equal(Object.hasOwn(candidate.packages, 'slim'), buildSlim);
    assert.equal(read('SHA256SUMS.txt').includes('-slim.exe'), buildSlim);
    assert.equal(candidate.release_notes, '新年好！');
    assert.ok(candidate.release_details.startsWith('### 改进'));
    const body = read('release-body.md');
    if (target === '4.10.0') {
      assert.ok(body.startsWith('[![鲸鲸新版本 4.10]'));
      assert.match(body, /发布页短文/);
      assert.doesNotMatch(body, /更新运行库。/);
      assert.match(candidate.release_details, /更新运行库。/);
      assert.equal(body.slice(body.indexOf('### 安装说明')), candidate.release_details.slice(candidate.release_details.indexOf('### 安装说明')));
    } else assert.equal(body, candidate.release_details);
    assert.equal(candidate.release_details.includes('-slim'), buildSlim);
    // 正式发布回写后，重新预览该版仍要反映已发布的附件。
    write('release-manifest.json', JSON.stringify(candidate));
    const preview = execFileSync(process.execPath, ['scripts/release-notes.js', target], { cwd: root, encoding: 'utf8' });
    assert.equal(preview.trimEnd(), candidate.release_details);
  }
});
