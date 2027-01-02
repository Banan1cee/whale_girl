'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { resolvePlatform } = require('../scripts/platform-version');

function fixture() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-platform-version-'));
  fs.writeFileSync(path.join(root, 'package.json'), JSON.stringify({ version: '4.2.2' }));
  return root;
}

test('Windows 平台读取根目录 package.json', () => {
  const root = fixture();
  assert.equal(resolvePlatform('windows', {}, root).version, '4.2.2');
});

test('平台 tag 必须使用对应前缀且版本一致', () => {
  const root = fixture();
  assert.equal(resolvePlatform('windows', { tag: 'windows-v4.2.2' }, root).version, '4.2.2');
  assert.throws(() => resolvePlatform('windows', { tag: 'macos-v4.2.2' }, root), /windows-v/);
  assert.throws(() => resolvePlatform('unknown', {}, root), /未知平台/);
});

const { platformFeeds } = require('../scripts/platform-releases');
const { selectUpdate } = require('../scripts/check-platform-update');

test('五个平台独立版本、标签严格匹配', () => {
  for (const platform of ['windows', 'linux', 'docker', 'macos', 'android']) {
    const { version } = resolvePlatform(platform);
    assert.equal(resolvePlatform(platform, { tag: platform + '-v' + version }).version, version);
    assert.throws(() => resolvePlatform(platform, { tag: platform + '-v99.99.99' }));
    assert.throws(() => resolvePlatform(platform, { tag: 'v' + version }));
  }
});

test('逐平台取有对应资产的最高稳定版，桌面和服务端不串包', () => {
  const item = (tag_name, ...files) => ({ tag_name, published_at: '2026-01-01', assets: files.map(name => ({ name })) });
  const releases = [
    item('windows-v4.6.0', 'whale-girl-4.6.0-setup.exe', 'SHA256SUMS.txt', 'release-manifest.json', 'whale-girl-4.6.0-slim.exe'),
    item('windows-v4.7.0', 'release-manifest.json'),
    item('docker-v0.10.0', 'whale-docker-0.10.0.tar.gz'),
    item('docker-v0.9.9', 'whale-docker-0.9.9.tar.gz'),
    item('linux-v0.3.0', 'whale-linux-server-0.3.0.tar.gz', 'whale-linux-server-0.3.0-slim.tar.gz'),
    item('linux-v0.2.0', 'whale-linux-desktop-0.2.0.tar.gz'),
    { ...item('docker-v1.0.0', 'whale-docker-1.0.0.tar.gz'), draft: true },
    { ...item('docker-v2.0.0', 'whale-docker-2.0.0.tar.gz'), prerelease: true },
    item('macos-v1.2.0', 'whale-macos-1.2.0.dmg'),
    item('android-v1.2.0', 'whale-macos-1.2.0.dmg'),
  ];
  const feeds = platformFeeds(releases);
  assert.equal(feeds.windows.files.length, 4);
  assert.equal(feeds.docker.latest, '0.10.0');
  assert.equal(feeds.linux.latest, '0.3.0');
  assert.equal(platformFeeds(releases, { desktop: true }).linux.latest, '0.2.0');
  assert.equal(feeds.macos.latest, '1.2.0');
  assert.equal(feeds.android.latest, null);
  assert.equal(selectUpdate('docker', '0.9.9', feeds.docker).available, true);
  for (const version of ['24.24.0', '24.24.1', '25.0.0']) {
    assert.match(selectUpdate('linux', '0.1.0', feeds.linux, version).download, /-slim\.tar\.gz$/);
  }
  for (const version of ['22.24.0', '24.23.99', '24.24.0-rc.1', 'invalid']) {
    assert.match(selectUpdate('linux', '0.1.0', feeds.linux, version).download, /0\.3\.0\.tar\.gz$/);
  }
  assert.match(selectUpdate('linux', '0.1.0', feeds.linux, '20.0.0').download, /0\.3\.0\.tar\.gz$/);
  assert.equal(selectUpdate('linux', '0.3.0', feeds.linux).available, false);
  assert.throws(() => selectUpdate('docker', '0.1.0', feeds.linux));
});

test('Linux 发布包保留内核兼容版本，更新仍使用 Linux 独立版本', t => {
  const { execFileSync } = require('node:child_process');
  const root = fixture();
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const file = path.join(root, 'package.json');
  const script = require.resolve('../scripts/platform-version');
  for (let attempt = 0; attempt < 2; attempt++) {
    execFileSync(process.execPath, [script, 'linux', '--stage', file]);
    const pkg = JSON.parse(fs.readFileSync(file, 'utf8'));
    assert.equal(pkg.version, resolvePlatform('linux').version);
    assert.equal(pkg.coreVersion, require('../package.json').version);
    assert.equal(pkg.updateEpoch, 0);
  }
  fs.mkdirSync(path.join(root, 'src', 'infra'), { recursive: true });
  const runtime = path.join(root, 'src', 'infra', 'runtimeVersion.js');
  fs.copyFileSync(require.resolve('../src/infra/runtimeVersion'), runtime);
  assert.deepEqual(require(runtime), {
    coreVersion: require('../package.json').version,
    packageVersion: resolvePlatform('linux').version,
  });
});
