'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const vm = require('node:vm');
const {execFileSync} = require('node:child_process');
const {validate, initialize, zip} = require('../scripts/theme-dev');

async function main() {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(),'whale-workspace-'));
  try {
    const project = initialize(path.join(temp,'sample-editor'),'workspace');
    const cli = path.join(project,'.whale-dev/theme-dev.js');
    const entries = require(path.join(project,'.whale-dev/catalog.json'));
    const {files,theme} = validate(project);
    assert.deepEqual([...entries.permissions].sort(),
      [...require('../src/services/pluginProtocolRegistry.json').themes.packageSchema.permissions].sort());
    assert.ok(entries.models['stickers.gallery'].requests.includes('recent'));
    assert.ok(entries.models['themes.installed'].requests.includes('startup'));
    assert.ok(entries.features.find(f => f.id === 'stickers.packs').actions.includes('importLocal'));
    assert.ok(entries.features.find(f => f.id === 'plugins.plugins').actions.includes('settings'));
    assert.equal(files.size,5);
    assert.ok(!zip(files).includes(Buffer.from('whalePreviewCatalog')));
    assert.match(execFileSync(process.execPath,[cli,'list','knowledge'],{encoding:'utf8'}),/persona.knowledge/);
    assert.equal(new Set(entries.features.map(f=>f.page)).size,11);
    const inspect = id => JSON.parse(execFileSync(process.execPath,[cli,'inspect',id],{encoding:'utf8'}));
    const preset = inspect('persona.presets');
    assert.equal(preset.permission,'persona.read');
    assert.equal(preset.actions.find(a=>a.action==='exportPrompt').method,'pages.execute');
    assert.equal(preset.actions.find(a=>a.action==='editTitle').method,'features.run');
    assert.equal(inspect('reminders.diary').pageFields.write,'reminders.settings.write');
    assert.equal(inspect('settings.api.chat').settings.some(f=>f.path==='provider'),true);
    assert.match(execFileSync(process.execPath,[cli,'list','仅分享提示词'],{encoding:'utf8'}),/persona.presets#exportPrompt/);
    assert.match(execFileSync(process.execPath,[cli,'list','写日记时间'],{encoding:'utf8'}),/diary.time/);
    const dev = require(cli);
    const wallpaper = path.join(temp,'art-work');
    fs.mkdirSync(path.join(wallpaper,'background'),{recursive:true});
    fs.copyFileSync(path.join(project,'plugin.json'),path.join(wallpaper,'plugin.json'));
    fs.writeFileSync(path.join(wallpaper,'theme.json'),JSON.stringify({
      schema:1, id:theme.id, name:theme.name,
      background:{html:'background/paper.html',script:'background/paint.js'}
    }));
    fs.writeFileSync(path.join(wallpaper,'background/paper.html'),'<html><head></head><body></body></html>');
    fs.writeFileSync(path.join(wallpaper,'background/paint.js'),'void 0;');
    assert.equal(dev.validate(wallpaper).files.size,4);
    const paper = dev.previewServer(wallpaper);
    try {
      await new Promise(resolve=>paper.listen(0,'127.0.0.1',resolve));
      const html = await (await fetch('http://127.0.0.1:'+paper.address().port+'/')).text();
      assert.match(html,/background\/paint\.js/);
      assert.doesNotMatch(html,/__whale\/mock/);
    } finally {
      await new Promise(resolve=>paper.close(resolve));
    }
    const server = dev.previewServer(project);
    try {
      await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
      const url = 'http://127.0.0.1:'+server.address().port+'/__whale/mock.js';
      const script = await (await fetch(url)).text();
      const window = {dispatchEvent(){}};
      vm.runInNewContext(script,{window,CustomEvent:class{}});
      const api = window.whale;
      assert.equal((await api.ready()).sdkVersion,'1.1.0');
      assert.equal((await api.features.list()).length,entries.features.length);
      assert.equal((await api.settings.fields()).length,entries.fields.length);
      const chatFields=await api.settings.describe('settings.api.vision');
      assert.ok(chatFields.some(field=>field.visibleWhen?.field==='visionProvider'));
      assert.equal(Object.values(entries.pageFields).flatMap(v=>v.fields).length,39);
      await assert.rejects(api.pages.fields('reminders.diary'),{code:'FEATURE_INACTIVE'});
      const state=await api.pages.describe('status.overview');
      assert.equal(state.id,'status.overview');
      assert.equal(state.actions[0].editor,false);
      await assert.rejects(api.pages.describe('persona.profile'),{code:'FEATURE_INACTIVE'});
      await assert.rejects(api.pages.describe('status.host',{signal:{aborted:true}}),{code:'FEATURE_CANCELLED'});
      await assert.rejects(api.pages.execute('status.host','refresh'),{code:'FEATURE_INACTIVE'});
      let actions=0;
      for (const entry of entries.features) {
        await api.navigation.navigate(entry.page);
        const page=await api.pages.describe(entry.id);
        assert.deepEqual(Array.from(page.actions,command=>command.action),entry.actions);
        for (const command of page.actions) {
          assert.ok(command.label && command.label!==command.action,entry.id+' '+command.action);
          assert.equal(command.editor,!entries.models[entry.id].requests.includes(command.action));
          actions++;
        }
      }
      assert.equal(actions,290);
      assert.equal(typeof api.features.bind,'function');
      assert.equal(typeof api.features.run,'function');
      await assert.rejects(api.settings.updateFields({'deepseek.temperature':1}),{code:'PERMISSION_DENIED'});
      const file = path.join(project,'theme.json');
      for (const patch of [
        {permissions:['features.invoke']},
        {permissions:['settings.fields.read']},
        {permissions:['settings.fields.write']},
        {permissions:['features.embed','unknown']},
        {compatibility:{sdk:'^1.2.0'}},
        {compatibility:{platforms:['linux']}},
        {permissions:['features.embed','features.embed']},
        {compatibility:{sdk:'1.0.0'}},
        {ui:undefined}
      ]) {
        fs.writeFileSync(file,JSON.stringify({...theme,...patch}));
        assert.throws(()=>validate(project));
      }
    } finally {
      await new Promise(resolve=>server.close(resolve));
    }
  } finally {
    fs.rmSync(temp,{recursive:true,force:true});
  }
  console.log('Embedded workspace, schema and isolated preview passed');
}
main().catch(error=>{console.error(error);process.exitCode=1;});
