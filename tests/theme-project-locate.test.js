'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const vm = require('node:vm');
const {execFileSync} = require('node:child_process');
const {initialize, validate, locateFeature, developerCatalog} = require('../scripts/theme-dev');

// 工具和状态协议检查。Windows 按钮由 integration_test/theme_mouse_test.dart 验收。
const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-locate-'));
try {
  const desktop = initialize(path.join(temp, 'my-glass'), 'whalehaus');
  const starter = initialize(path.join(temp, 'my-desk'), 'selfdraw');
  const partial = initialize(path.join(temp, 'my-part'), 'partial');
  const catalog = developerCatalog();
  const pages = new Set();
  for (const section of catalog.features) {
    const result = locateFeature(desktop, section.id);
    assert.equal(result.edit, 'ui/pages/' + section.page + '.js', section.id);
    assert.equal(result.permission, catalog.models[section.id].permission);
    assert.deepEqual(result.actions.map(item => item.action), section.actions);
    pages.add(result.edit);
  }
  assert.equal(pages.size, 11);
  for (const directory of [desktop, starter]) {
    const cli = path.join(directory, '.whale-dev/theme-dev.js');
    for (const word of ['启动鲸鲸', '重试启动', '工作台', 'runtime.start', '运行诊断']) {
      const matches = execFileSync(process.execPath, [cli, 'list', word], {cwd:directory, encoding:'utf8'});
      assert.match(matches, word === '运行诊断' ? /^diagnostics\.checks\t/m : /^status\.overview\t/m, word);
    }
    const overview = locateFeature(directory, 'status.overview');
    if (directory === desktop) {
      assert.deepEqual(overview.homeButton, {
        selector:'#power', edit:'ui/index.html', handler:'ui/app.js',
        style:'ui/style.css', label:'ui/runtime.js', menu:'ui/controls.js'
      });
      const found = execFileSync(process.execPath,[cli,'list','工作台首页'],{cwd:directory,encoding:'utf8'});
      assert.match(found,/^status\.overview\t/m);
    } else assert.equal(overview.homeButton,undefined);
    assert.equal(locateFeature(directory,'diagnostics.checks').homeButton,undefined);
    assert.deepEqual(overview.start, {
      method:'runtime.start', permission:'runtime.control',
      declared:validate(directory).theme.permissions.includes('runtime.control'),
      requiresUserAction:true
    });
    assert.equal(locateFeature(directory,'diagnostics.checks').start.method,'runtime.start');
    assert.equal(locateFeature(directory,'status.activity').start,undefined);
    const output = execFileSync(process.execPath, [cli, 'locate', '.', 'diagnostics.checks'],
      {cwd:directory,encoding:'utf8'});
    const result = JSON.parse(output);
    assert.equal(result.edit, directory === desktop ? 'ui/pages/diagnostics.js' : 'ui/app.js');
    assert.deepEqual(result.shared, directory === desktop ? ['ui/runtime.js','ui/runtime.css'] : ['ui/host.js']);
    assert.equal(result.actions.find(item=>item.action === 'uia').method, 'features.run');
    const {files} = validate(directory);
    for (const name of [result.edit, result.entryHtml, ...result.shared]) assert.ok(files.has(name),name);
    assert.ok(!files.has('README.md'));
    assert.match(fs.readFileSync(path.join(directory,'README.md'),'utf8'),/locate \. diagnostics\.checks/);
  }
  assert.throws(()=>locateFeature(starter, 'unknown.page'), /Unknown feature/);
  assert.throws(()=>locateFeature(partial,'diagnostics.checks'), /No HTML surface/);
  assert.equal(locateFeature(partial,'status.overview').entryHtml, 'ui/status.html');
  const entry = path.join(desktop,'ui/index.html');
  fs.writeFileSync(entry,fs.readFileSync(entry,'utf8').replace('id="power"','id="custom-action"'));
  assert.equal(locateFeature(desktop,'status.overview').homeButton,undefined);

  // 只读取开发工具的状态数据，不安装客户端、不构造按钮或调用业务命令。
  const window = {};
  const context = {window, CustomEvent:class {}};
  vm.runInNewContext(fs.readFileSync(path.join(starter,'.whale-dev/mock-sdk.js'),'utf8'),context);
  vm.runInNewContext(fs.readFileSync(path.join(desktop,'ui/runtime.js'),'utf8'),context);
  const views = [];
  window.whale.events.on('runtime.changed', status => views.push(window.WhaleRuntime.describe(status)));
  const {setRuntime} = window.whalePreview;
  setRuntime({busy:true,operation:'starting'});
  setRuntime({busy:false,startupIssue:'incomplete'});
  setRuntime({running:true,ready:true,bridgeConnected:true,wechatConnected:true});
  setRuntime({busy:true,operation:'stopping'});
  assert.deepEqual(views.map(view=>view.tone), ['busy','issue','ok','busy']);
  assert.equal(views[1].action,'重试启动');
  assert.equal(views[3].title,'正在停止鲸鲸');
  assert.throws(()=>setRuntime({startupIssue:'unknown'}), /Invalid mock status/);
  assert.throws(()=>setRuntime({operation:'unknown'}), /Invalid mock status/);
  console.log('Offline authoring tools and runtime states verified for ' + catalog.features.length + ' sections.');
} finally {
  fs.rmSync(temp, {recursive:true, force:true});
}
