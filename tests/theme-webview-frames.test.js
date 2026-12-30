'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const {execFileSync, spawnSync} = require('node:child_process');

// Only the build tree may receive the integration. The package may be shared
// by other projects or read-only on CI.
const windows = path.resolve(__dirname, '../launcher_flutter/windows');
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

if (spawnSync('cmake', ['--version'], {windowsHide:true}).status === 0) {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'theme-frames-'));
  try {
    const sub = path.join(temp, 'custom_platform_view');
    fs.mkdirSync(sub);
    const source = path.join(sub, 'texture_bridge.cc');
    const expected = 'if (SUCCEEDED(capture_session_->StartCapture())) { return true; }';
    const cmake = [
      'cmake_minimum_required(VERSION 3.14)',
      'project(check NONE)',
      'set_source_files_properties(custom_platform_view/texture_bridge.cc "${CMAKE_BINARY_DIR}/theme_texture_bridge.cc" PROPERTIES HEADER_FILE_ONLY TRUE)',
      'add_library(stub OBJECT custom_platform_view/texture_bridge.cc)',
      'set_target_properties(stub PROPERTIES LINKER_LANGUAGE CXX)',
      'include("' + windows.replaceAll('\\','/') + '/theme_webview_frames.cmake")',
      'whale_configure_webview_frames(stub)',
      'get_target_property(items stub SOURCES)',
      'file(WRITE "${CMAKE_BINARY_DIR}/selected.txt" "${items}")',
    ].join('\n');
    fs.writeFileSync(path.join(temp,'CMakeLists.txt'),cmake);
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
  } finally {
    fs.rmSync(temp,{recursive:true,force:true});
  }
}
console.log('theme-webview-frames ok');
