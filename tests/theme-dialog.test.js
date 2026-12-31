'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const kit = require('../scripts/theme-dev');
const registry = require('../src/services/pluginProtocolRegistry.json');
const root = path.join(__dirname, '../launcher_flutter');
const sdk = fs.readFileSync(path.join(root,'lib/data/theme/theme_sdk.dart'),'utf8')
  .split("r'''")[1].split("''';")[0];

async function main() {
  const spec = {
    border:'#183C70', borderStyle:'double', borderWidth:3,corner:20,blur:15,opacity:0.94,
    title:{text:'设置 · {text}',weight:600},body:{color:'#102344'},surface:'#ffffff',
    confirm:{text:'同意',icon:'check',surface:'#194EDC',color:'#ffffff'},
    labels:{'关闭':'返回'},dark:{surface:'#112244',body:{color:'#F1F8FF'},
      variants:{prompt:{confirm:{text:'写入',color:'#EAF4FF'}}}},
    variants:{prompt:{confirm:{text:'提交',height:46},input:{corner:10}}}
  };
  assert.deepEqual(kit.developerCatalog().dialogStyle, registry.themes.packageSchema.dialogStyle);
  kit.validatePermissions({dialog:spec});
  const guide=fs.readFileSync(path.join(root,'docs/theme-self-draw.md'),'utf8');
  const example=JSON.parse(guide.split('## 全局弹窗')[1].split('~~~json')[1].split('~~~')[0]);
  kit.validatePermissions(example);
  assert.deepEqual(kit.validate(path.join(root, 'examples/dialog-theme')).theme, example);
  kit.validateDialogSpec({controls:{checkbox:{style:'switch',size:18},switch:{tapTarget:'shrink'}}});
  for (const dialog of [
    null,[],{controls:{slider:{trackHeight:22}}},{controls:{switch:{tapTarget:'none'}}},{byTitle:{'':{}}},{actions:{'x':{iconPosition:'bottom'}}},
    {actions:{'x':{text:''}}},{byTitle:{'设置':{byTitle:{}}}},{unknown:true},{border:'#GGGG00'},{body:{color:'#fff'}},{corner:1.2},
    {confirm:{text:''}},{cancel:{text:'first\nsecond'}},{title:{weight:110}},
    {shadowOpacity:2},{reverse:1},{variants:{'a b':{}}},{variants:{alert:{variants:{}}}},
    {dark:{dark:{}}},{labels:{'a':false}},{input:{focus:'url(icon)'}},
    {dark:{confirm:{color:'#111111',surface:'#111111'}}},
    {button:{color:'#ffffff'},variants:{x:{danger:{surface:'#ffffff'}}}},
    {body:{color:'#222222'},dark:{variants:{confirm:{surface:'#222222'}}}}
  ]) {
    assert.throws(()=>kit.validatePermissions({dialog}), /dialog/, JSON.stringify(dialog));
  }
  const requests=[];
  const window = {whalePreviewDialog:spec,addEventListener(){},
    flutter_inappwebview:{callHandler:async (_,request)=>{
      requests.push(request);
      if (request.method === 'dialogs.catalog') {
        return {ok:true,id:request.id,result:kit.developerCatalog().dialogStyle};
      }
      return {ok:true,id:request.id,result:request.params.kind==='prompt'?'鲸鲸':true};
    }}};
  const button = {style:{},dataset:{whaleRole:'confirm'},textContent:'确定'};
  const title = {style:{},textContent:'人设'};
  const input = {style:{}};
  const rootDialog = {style:{},setAttribute(){},
    querySelector:key=>key.includes('whale-title')?title:null,
    querySelectorAll:key=>key.includes('button')?[button]:key.includes('input')?[input]:[]};
  vm.runInNewContext(sdk,{window,document:{},setTimeout,clearTimeout});
  const api = window.whale.dialogs;
  assert(Object.isFrozen(api));
  assert.equal(api.decorate(rootDialog,'prompt'), rootDialog);
  assert.equal(title.textContent,'设置 · 人设');
  assert.equal(button.textContent,'提交');
  assert.equal(input.style.borderRadius,'10px');
  assert.equal(rootDialog.style.borderStyle,'double');
  assert.equal(button.style.minHeight,'46px');
  await api.configure({dark:true,solid:true,still:true,style:{borderWidth:2}});
  api.decorate(rootDialog,'prompt');
  assert.equal(button.textContent,'写入');
  assert.equal(title.textContent,'设置 · 人设');
  assert.equal(rootDialog.style.borderWidth,'2px');
  assert.equal(rootDialog.style.backdropFilter,'none');
  assert.equal(rootDialog.style.animationDuration,'0s');
  await api.get('confirm');
  assert.equal(await api.prompt({title:'修改',label:'姓名'}),'鲸鲸');
  await api.confirm({title:'保存',confirm:'保存更改'});
  await api.choice({title:'选项',actions:[{id:'save',label:'保存'}]});
  await api.alert({title:'完成'});
  assert.deepEqual(requests.map(r=>r.method),
    ['dialogs.configure','dialogs.get',...Array(4).fill('dialogs.show')]);
  assert.deepEqual(requests.slice(2).map(r=>r.params.kind),['prompt','confirm','choice','alert']);
  assert.equal(requests[1].params.variant,'confirm');
  assert.equal(requests[3].params.confirm,'保存更改');
  assert.equal(spec.variants.prompt.confirm.text,'提交');
  assert.equal(spec.borderWidth,3);
  api.decorate(rootDialog,'prompt',true,{byTitle:{'人设':{actions:{'确定':{text:'完成',borderStyle:'dotted'}}}}});
  assert.equal(button.textContent,'完成');
  assert.equal(button.style.borderStyle,'dotted');
  assert.equal(api.defaults('prompt',true).confirm.text,'写入');
  assert.equal(api.defaults('prompt',false).borderWidth,3);
  assert.deepEqual(await api.catalog(),kit.developerCatalog().dialogStyle);
  const draft = api.resolve({dark:true,style:{dark:{variants:{prompt:{confirm:{height:53}}}}}},'prompt','人设');
  assert.equal(draft.confirm.height,53);
  assert.equal(draft.confirm.text,'写入');
  assert.equal(draft.borderWidth,3);
  assert.equal(api.defaults('prompt',true).confirm.height,46);
  await api.configure();
  api.decorate(rootDialog,'prompt',false);
  assert.equal(button.textContent,'提交');
  assert.notEqual(button.style.borderStyle,'dotted');
  console.log('theme dialog contract, layered styles and callbacks passed');
}

main().catch(error=>{console.error(error);process.exitCode=1;});
