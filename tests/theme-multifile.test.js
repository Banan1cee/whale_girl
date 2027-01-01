'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const vm = require('node:vm');
const {createHash} = require('node:crypto');
const {validate, previewServer, zip, initialize} = require('../scripts/theme-dev');

async function main() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'theme-multi-'));
  const write = (name, data) => fs.writeFileSync(path.join(dir, name), typeof data === 'string' ? data : JSON.stringify(data));
  const manifest = {format: 'whale-plugin/1', kind: 'theme', id: 'shared', name: 'Shared', version: '1.0.0',
    runtime: 'theme-runtime', entry: 'theme.json', minAppVersion: '4.10.0'};
  const assets = ['ui/style.css', 'ui/app.mjs', 'ui/title.txt', 'ui/card.html', 'ui/info.json'];
  const ui = {layout: 'full', engine: 'webview2', fallback: 'native', entry: 'ui/index.htm', assets};
  const theme = {schema: 1, id: manifest.id, name: manifest.name, ui};
  try {
    fs.mkdirSync(path.join(dir, 'ui'));
    write('plugin.json', manifest);
    write('theme.json', theme);
    write('ui/index.htm', '<html><head></head><body></body></html>');
    write('ui/style.css', 'body{color:navy}');
    write('ui/app.mjs', 'export const text = "demo";');
    write('ui/title.txt', '鲸鲸');
    write('ui/card.html', '<strong>设置</strong>');
    write('ui/info.json', {title: '主题'});
    write('private.txt', 'not packaged');
    const full = validate(dir);
    assert.equal(full.files.size, 8);
    assert.ok(!zip(full.files).includes(Buffer.from('not packaged')));
    const server = previewServer(dir);
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    try {
      const base = 'http://127.0.0.1:' + server.address().port;
      const get = name => fetch(base + '/' + name);
      assert.match((await get('ui/app.mjs')).headers.get('content-type'), /text\/javascript/);
      const window = {};
      vm.runInNewContext(await (await get('__whale/mock.js')).text(), {window});
      assert.equal(await window.whale.assets.readText('ui/title.txt'), '鲸鲸');
      assert.equal((await window.whale.assets.readJson('ui/info.json')).title, '主题');
      for (const name of ['ui/index.htm', 'private.txt', '../plugin.json', 'theme.json', 'ui/app.mjs', '__proto__']) {
        await assert.rejects(window.whale.assets.readText(name), {code: 'ASSET_NOT_FOUND'});
      }
    } finally {await new Promise(resolve => server.close(resolve));}
    write('theme.json', {...theme, ui: {assets, surfaces: ['settings', 'status'].map(page =>
      ({page, engine: 'webview2', entry: ui.entry}))}});
    assert.equal(validate(dir).files.size, 8);
    write('theme.json', {...theme, background: {html: ui.entry}, ui: {assets}});
    assert.equal(validate(dir).files.size, 8);
    for (const extra of ['theme.json', 'plugin.json', 'ui/index.htm', 'ui/APP.mjs', 'ui/con.json', 'ui/./info.json']) {
      write('theme.json', {...theme, ui: {...ui, assets: [...assets, extra]}});
      assert.throws(() => validate(dir));
    }
    write('theme.json', theme);
    write('plugin.json', {...manifest, minAppVersion: '4.9.0'});
    assert.throws(() => validate(dir), /4\.10\.0/);
    write('plugin.json', manifest);
    write('ui/info.json', 'bad');
    assert.throws(() => validate(dir));
    write('ui/info.json', {});
    write('ui/title.txt', 'x'.repeat(262145));
    assert.throws(() => validate(dir));
    const example = validate(path.join(__dirname, '../launcher_flutter/examples/whalehaus'));
    assert.equal(example.files.size, 33);
    for (const ext of ['css','js']) assert.ok(example.files.has('ui/dialog-studio.' + ext));
    assert.equal(example.manifest.version, '2.4.0');
    // 整窗快照会阻塞高刷新率下的连续收展。只允许主题内部对局部元素做补间。
    const app = example.files.get('ui/app.js').toString();
    const css = example.files.get('ui/style.css').toString();
    const sheet = example.files.get('ui/workbench.css').toString();
    assert.equal(app.includes('startViewTransition'),false);
    assert.equal(css.includes('::view-transition'),false);
    for(const cue of ['resizeRail','tabBox','moveTab','tactile','matchCharacter']) {
      assert.equal(app.includes('function '+cue+'('),true,cue);
    }
    for(const cls of ['.tab-marker','.surface-light','--cut'])assert.equal(sheet.includes(cls),true,cls);
    for(const asset of ['jingjing.png','working.webp','preferences.webp'])assert.ok(example.files.has('ui/'+asset));
    assert.equal(createHash('sha256').update(zip(example.files)).digest('hex'),
      '74c1b7f313922c5a22b74074bd8097cdae940f83c936e2431450e081247592f5');
    const project = path.join(dir, 'my-glass');
    initialize(project, 'whalehaus');
    const files = validate(project).files;
    assert.ok(files.has('ui/liquid-glass.js'));
    assert.ok(!files.has('.whale-dev/mock-sdk.js'));
    console.log('Multi-file theme packaging and preview passed');
  } finally {fs.rmSync(dir, {recursive:true, force:true});}
}
main().catch(error => { console.error(error); process.exitCode = 1; });
