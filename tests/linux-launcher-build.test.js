'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { plan, verifyLinuxArchive } = require('../scripts/package-payload');
const { resolvePlatform } = require('../scripts/platform-version');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');
const workflow = read('.github/workflows/linux.yml');

test('解压目录入口在打开窗口前检查动态加载的 OpenGL ES 运行库', () => {
  const entry = plan('linux-desktop').find(item => item.target === 'start.sh');
  assert.ok(entry);
  assert.ok(!plan('linux-server').some(item => item.target === 'start.sh'));
  assert.match(read(entry.source), /libGLESv2\.so\.2/);
  assert.match(read('installer/linux/smoke-launcher.sh'), /launch-desktop\.sh/);
  assert.match(workflow, /libgles2/);
});

test('Linux 发布和桌面回归都安装托盘库并保留动态主题图标', () => {
  for (const job of ['flutter-linux', 'package-server']) {
    const section = workflow.split('  ' + job + ':')[1].split(/\n  [a-z-]+:\n/)[0];
    assert.match(section, /libayatana-appindicator3-dev/);
    assert.match(section, /libwebkit2gtk-4.1-dev bubblewrap xdg-dbus-proxy/);
    assert.ok(section.includes('test -s launcher_flutter/build/linux/x64/release/bundle/lib/libwhale_theme_webkit.so'));
    assert.match(section, /flutter build linux --release .*--no-tree-shake-icons/);
  }
  assert.match(workflow, /xvfb-run.*smoke-launcher/);
  for (const test of ['linux-desktop-reset', 'flutter-diagnostic-export', 'platform-version']) {
    assert.ok(workflow.includes('node tests/' + test + '.test.js'), test);
  }
  assert.match(workflow, /'launcher_flutter\/linux\/\*\*'/);
});

test('Linux 原生构建兼容动态 IconData，弃用告警仅允许在托盘插件降级', () => {
  const cmake = read('launcher_flutter/linux/CMakeLists.txt');
  const flutter = read('launcher_flutter/linux/flutter/CMakeLists.txt');
  assert.match(flutter, /TREE_SHAKE_ICONS=false/);
  assert.match(cmake, /target_compile_options\(tray_manager_plugin PRIVATE -Wno-error=deprecated-declarations\)/);
  assert.match(cmake, /target_compile_options\(\$\{TARGET\} PRIVATE -Wall -Werror\)/);
});

test('Linux 归档按实际打包清单验收，允许共享 FFmpeg 模块，拒绝其他平台文件和缺失的运行时', () => {
  const { version } = resolvePlatform('linux');
  for (const profile of ['linux-desktop', 'linux-server']) {
    const root = 'whale-' + profile + '-' + version;
    const files = plan(profile).map(item => item.target);
    files.push('runtime/ffmpeg/bin/ffmpeg');
    if (profile === 'linux-desktop') {
      for (const asset of ['whale_launcher', 'lib/libapp.so', 'data/icudtl.dat', 'data/flutter_assets/AssetManifest.bin']) {
        files.push('launcher_flutter/build/linux/x64/release/bundle/' + asset);
      }
    }
    const list = entries => [root + '/', ...entries.map(name => root + '/' + name)].join('\n') + '\n';
    const check = entries => verifyLinuxArchive(root + '-slim.tar.gz', list(entries));
    assert.doesNotThrow(() => check(files));
    assert.doesNotThrow(() => verifyLinuxArchive(root + '.tar.gz', list([...files, 'runtime/node'])));
    assert.throws(() => verifyLinuxArchive(root + '.tar.gz', list(files)));
    assert.throws(() => check(files.filter(name => name !== 'bridge/ffmpeg_runtime.py')));
    assert.throws(() => check(files.filter(name => name !== 'docs/NOTICE.md')));
    for (const extra of ['runtime/node', 'runtime/python/python.exe', 'bridge/__main__.py',
      'docs/CHANGELOG.md', 'vendor/lib.js', '../outside']) {
      assert.throws(() => check([...files, extra]), extra);
    }
  }
  assert.match(workflow, /node scripts\/package-payload.js verify-linux/);
});
test('Linux 桌面和服务器执行与内核相同的 Node 24.24 版本检查', () => {
  assert.equal(JSON.parse(read('package.json')).engines.node, '>=24.24.0');
  const { supported } = require('../src/infra/nodeRuntime');
  for (const version of ['v24.24.0', '24.24.1', '25.0.0']) assert.ok(supported(version));
  for (const version of ['v22.24.0', '24.23.99', '24.24.0-rc.1', '', '24.24']) assert.ok(!supported(version));
  for (const script of ['installer/linux/launch-desktop.sh', 'installer/linux/server/install.sh']) {
    assert.match(read(script), /src\/infra\/nodeRuntime\.js/);
  }
});

test('桌面包在实际启动时核对旧后台，--check 不切换运行目录', () => {
  const script = read('installer/linux/launch-desktop.sh');
  const prepare = script.indexOf('./linux/bin/whale-linux desktop-prepare');
  assert.ok(prepare > script.indexOf('= --check'));
  assert.ok(prepare < script.indexOf('exec "$launcher"'));
});
