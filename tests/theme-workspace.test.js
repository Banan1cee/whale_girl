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
    assert.ok(entries.features.find(f => f.id === 'stickers.packs').actions.includes('importLocal'));
    assert.ok(entries.features.find(f => f.id === 'plugins.plugins').actions.includes('settings'));
    assert.equal(files.size,5);
    assert.ok(!zip(files).includes(Buffer.from('whalePreviewCatalog')));
    assert.match(execFileSync(process.execPath,[cli,'list','knowledge'],{encoding:'utf8'}),/persona.knowledge/);
    assert.equal(new Set(entries.features.map(f=>f.page)).size,11);
    const dev = require(cli);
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
