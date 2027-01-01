'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const {execFileSync, spawnSync} = require('node:child_process');

// Only the build tree may receive the integration. The package may be shared
// by other projects or read-only on CI.
const windows = path.resolve(__dirname, '../launcher_flutter/windows');
const runner = fs.readFileSync(path.join(windows, 'runner/main.cpp'), 'utf8');
const windowProc = fs.readFileSync(path.join(windows, 'runner/flutter_window.cpp'), 'utf8');
assert.match(windowProc, /if \(result\) \{\s*return \*result;\s*\}[\s\S]*message == WM_CLOSE[\s\S]*whale_theme::kClosingWindow/);
assert.match(runner, /PreferSeparateUiThread\(&project\);[\s\S]*FlutterWindow window\(project\)/);
const rules = fs.readFileSync(path.join(windows, 'CMakeLists.txt'), 'utf8');
assert.match(rules, /include\(theme_webview_frames\.cmake\)/);
assert.match(rules, /whale_configure_webview_frames\(flutter_inappwebview_windows_plugin\)/);
const header = fs.readFileSync(path.join(windows, 'theme_webview_frames.h'), 'utf8');
assert.match(header, /QueryInterface\(/);
assert.match(header, /put_MinUpdateInterval\(/);
assert.match(header, /EnumDisplaySettingsW\(/);
for(const fps of [30,60,120,240,480,600]){
  assert.ok(header.includes('IntervalForRefreshRate('+fps+') == '+Math.floor(1e7/Math.min(fps,480))));
}

const compiler = ['g++', 'clang++'].find(name =>
  spawnSync(name, ['--version'], {windowsHide: true}).status === 0);
if (compiler) {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'theme-lifetime-'));
  try {
    for (const name of ['theme_webview_texture.h', 'theme_webview_lifetime.h', 'theme_window_messages.h', 'theme_webview_replies.h']) {
      fs.copyFileSync(path.join(windows, name), path.join(temp, name));
    }
    fs.copyFileSync(path.join(windows, 'runner/ui_thread_policy.h'), path.join(temp, 'ui_thread_policy.h'));
    fs.copyFileSync(path.join(__dirname, 'fixtures/theme-webview-lifetime.cpp'), path.join(temp, 'test.cpp'));
    const output = process.platform === 'win32' ? 'lifetime.exe' : 'lifetime';
    const options = {cwd: temp, windowsHide: true, stdio: 'pipe'};
    execFileSync(compiler, ['-std=c++17', 'test.cpp', '-o', output], options);
    execFileSync(path.join(temp, output), [], options);
  } finally {
    fs.rmSync(temp, {recursive: true, force: true});
  }
}

if (spawnSync('cmake', ['--version'], {windowsHide:true}).status === 0) {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'theme-frames-'));
  try {
    const sub = path.join(temp, 'custom_platform_view');
    fs.mkdirSync(sub);
    const source = path.join(sub, 'texture_bridge.cc');
    const expected = 'if (SUCCEEDED(capture_session_->StartCapture())) { return true; }';
    const bridge = 'custom_platform_view/texture_bridge.cc';
    const project = (sources, generated) => [
      'cmake_minimum_required(VERSION 3.14)',
      'project(check NONE)',
      'set_source_files_properties(' + sources.join(' ') + ' ' +
        generated.map(name => '"${CMAKE_BINARY_DIR}/' + name + '"').join(' ') +
        ' PROPERTIES HEADER_FILE_ONLY TRUE)',
      'add_library(stub OBJECT ' + sources.join(' ') + ')',
      'set_target_properties(stub PROPERTIES LINKER_LANGUAGE CXX)',
      'include("' + windows.replaceAll('\\','/') + '/theme_webview_frames.cmake")',
      'whale_configure_webview_frames(stub)',
      'get_target_property(items stub SOURCES)',
      'file(WRITE "${CMAKE_BINARY_DIR}/selected.txt" "${items}")',
    ].join('\n');
    fs.writeFileSync(path.join(temp,'CMakeLists.txt'), project([bridge], ['theme_texture_bridge.cc']));
    for (const [index,text] of [expected,'// Future version with a different capture path'].entries()) {
      const build = path.join(temp,'build'+index);
      fs.writeFileSync(source,text);
      execFileSync('cmake',['-S',temp,'-B',build],{windowsHide:true,stdio:'pipe'});
      assert.equal(fs.readFileSync(source,'utf8'),text);
      const selected=fs.readFileSync(path.join(build,'selected.txt'),'utf8');
      if (!index) {
        // CMake expands Windows short paths and may normalize directory case.
        // Compare the actual directory and exact filename, not the path spelling.
        assert.ok(path.isAbsolute(selected), selected);
        const generated = fs.realpathSync.native(selected);
        assert.equal(path.relative(fs.realpathSync.native(build), generated),
          'theme_texture_bridge.cc');
        const content=fs.readFileSync(generated,'utf8');
        assert.match(content,/ConfigureWebViewFrames\(capture_session_\.get\(\)\);\s*if \(SUCCEEDED\(capture_session_->StartCapture/);
        assert.equal(content.split('ConfigureWebViewFrames(').length,2);
      } else {
        assert.equal(selected,'custom_platform_view/texture_bridge.cc');
      }
    }
    // The manager also registers on a cold start with a native-only theme.
    // Verify that registration no longer creates a D3D device, and that
    // future plugin versions never receive a partial transformation.
    const manager = 'in_app_webview/in_app_webview_manager.cpp';
    const fixture = [
      '#include "in_app_webview_manager.h"',
      '    if (!rohelper_) {',
      '      if (!supported) return;',
      '      graphics_context_ = std::make_unique<GraphicsContext>(rohelper_.get());',
      '    }',
      '    windowClass_.lpszClassName = CustomPlatformView::CLASS_NAME;',
      '    if (string_equals(methodName, "createInAppWebView")) {',
      '      if (isSupported()) {',
      '        createInAppWebView(arguments, std::move(result));',
      '      }',
      '    }',
      '    InAppWebView::createInAppWebViewEnv(hwnd, true,',
      '        if (plugin && webViewEnv && webViewController && webViewCompositionController) {',
      '    windowWebViews.clear();',
    ].join('\n');
    const view = 'custom_platform_view/custom_platform_view.cc';
    const viewSource = 'texture_registrar_->UnregisterTexture(texture_id_, nullptr);';
    const stop = '    StopInternal();\n  }\n\n  void TextureBridge::StopInternal()';
    const managerCmake = project([manager, view, bridge],
      ['theme_webview_manager.cpp', 'theme_webview.cpp', 'theme_texture_bridge.cc']);
    const cases = [
      {name: 'gpu', capture: expected + '\n' + stop},
      {name: 'fallback', capture: expected + '\n' + stop, fallback: true},
      {name: 'other-version', version: '1.2.3', untouched: true},
      {name: 'other-manager', original: fixture.replace('windowWebViews.clear();', 'dispose();'), untouched: true},
      {name: 'other-capture', capture: '// changed stop', untouched: true},
    ];
    for (const {name, version = '0.7.0-beta.3', original = fixture,
      capture = stop, fallback = false, untouched = false} of cases) {
      const root = path.join(temp, 'plugin', 'windows');
      fs.mkdirSync(path.join(root, 'in_app_webview'), {recursive: true});
      fs.mkdirSync(path.join(root, 'custom_platform_view'), {recursive: true});
      fs.writeFileSync(path.join(root, view), viewSource);
      fs.writeFileSync(path.join(root, bridge), capture);
      fs.writeFileSync(path.join(root, '..', 'pubspec.yaml'), 'version: ' + version + '\n');
      fs.writeFileSync(path.join(root, 'CMakeLists.txt'), managerCmake);
      const src = path.join(root, manager);
      fs.writeFileSync(src, original);
      const build = path.join(temp, name);
      const flag = '-DFLUTTER_WEBVIEW_WINDOWS_USE_TEXTURE_FALLBACK=' + (fallback ? 'ON' : 'OFF');
      execFileSync('cmake', ['-S', root, '-B', build, flag], {windowsHide: true, stdio: 'pipe'});
      assert.equal(fs.readFileSync(src, 'utf8'), original);
      const selected = fs.readFileSync(path.join(build, 'selected.txt'), 'utf8').split(';');
      assert.equal(fs.readFileSync(path.join(root, view), 'utf8'), viewSource);
      assert.equal(fs.readFileSync(path.join(root, bridge), 'utf8'), capture);
      if (untouched) {
        assert.deepEqual(selected, [manager, view, bridge]);
        continue;
      }
      const generated = fs.realpathSync.native(selected[0]);
      assert.equal(selected.length, 3);
      const cleanup = fs.readFileSync(selected[2], 'utf8');
      assert.match(cleanup, /StopInternal\(\);[\s\S]*remove_Closed[\s\S]*frame_pool_ = nullptr/);
      assert.equal(cleanup.includes('ConfigureWebViewFrames'), !fallback);
      assert.equal(path.relative(fs.realpathSync.native(build), fs.realpathSync.native(selected[1])), 'theme_webview.cpp');
      const close = fs.readFileSync(selected[1], 'utf8');
      assert.doesNotMatch(close, /UnregisterTexture\(texture_id_, nullptr\)/);
      assert.match(close, /RetireTexture\([\s\S]*flutter_texture_[\s\S]*texture_bridge_/);
      assert.equal(path.relative(fs.realpathSync.native(build), generated), 'theme_webview_manager.cpp');
      const code = fs.readFileSync(generated, 'utf8');
      assert.match(code, /WatchWebViews\(this\)[\s\S]*createInAppWebView"[\s\S]*make_unique<GraphicsContext>[\s\S]*if \(isSupported\(\)\)/);
      assert.doesNotMatch(code.split('createInAppWebView"')[0], /make_unique<GraphicsContext>/);
      assert.match(code, /#include "theme_webview_lifetime.h"/);
      assert.match(code, /if \(!\*whaleOpen\) return;[\s\S]*if \(plugin && webViewEnv/);
      assert.match(code, /windowWebViews\.clear\(\);[\s\S]*ForgetWebViews\(this\)[\s\S]*graphics_context_\.reset\(\)/);
    }
  } finally {
    fs.rmSync(temp,{recursive:true,force:true});
  }
}
console.log('theme-webview-frames ok');
