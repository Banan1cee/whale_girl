'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const sourceRoot = process.env.WHALE_AUDIT_SOURCE || path.join(__dirname, '..');
const source = relative => require(path.join(sourceRoot, relative));
const { startServer } = source('server');
const { Store, readStoreFile } = source('src/memory/store');
const { loadConfig } = source('src/infra/config');
const { pipedSpawnBlocked, SKIP_REASON } = require('./support/spawn-env');
const stickers = source('src/adapters/stickers');
const { refreshWechatAccounts } = source('src/services/wechat');
const vision = source('src/adapters/vision');
function fixture(t) {
 const root=fs.mkdtempSync(path.join(os.tmpdir(),'whale-ux-'));
 t.after(()=>fs.rmSync(root,{recursive:true,force:true,maxRetries:6,retryDelay:60}));
 return root;
}
async function boot(t) {
 const root=fixture(t);
 fs.writeFileSync(path.join(root,'config.json'),JSON.stringify({watchConfig:false,server:{openBrowser:false}}));
 const app=await startServer({root,env:{},port:0,openBrowser:false});
 t.after(()=>app.close()); return app;
}

test('旧快照与增量读取仍兼容，迁移后继续使用记忆 v2',t=>{
 const root=fixture(t),file=path.join(root,'store.json');
 fs.writeFileSync(file,JSON.stringify({version:1,sessions:{}}));
 fs.writeFileSync(file+'.journal',JSON.stringify({sessions:{legacy:{messages:[{text:'旧格式'}],profiles:{}}}})+'\n');
 assert.equal(readStoreFile(file).sessions.legacy.messages[0].text,'旧格式');
 const store=new Store({file});t.after(()=>store.close());
 store.appendMessage('new',{text:'新格式'});store.flush();
 const reopened=new Store({file});t.after(()=>reopened.close());
 assert.equal(reopened.messages('new',1)[0].text,'新格式');
});

test('JSON 数组、null 和字符串返回 400，健康检查包含实例身份',async t=>{
 const app=await boot(t);const health=await(await fetch(app.url+'/healthz')).json();
 assert.equal(health.service,'whale-girl');assert.equal(health.pid,process.pid);
 for(const body of ['null','[]','"text"']) {
  const res=await fetch(app.url+'/api/settings',{method:'POST',headers:{'content-type':'application/json'},body});assert.equal(res.status,400);
 }
});

test('大于2MB的合法图片请求可以进入视觉服务，超限请求保留413',async t=>{
 const app=await boot(t);const previous=vision.describe;
 vision.describe=async(config,input)=> {assert.ok(input.imageBase64.length>2*1024*1024);return '识别结果';};
 try {
  const res=await fetch(app.url+'/api/vision',{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({image:'A'.repeat(3*1024*1024),mime:'image/jpeg'})});
  assert.equal(res.status,200);assert.equal((await res.json()).text,'识别结果');
  const tooLarge=await fetch(app.url+'/api/vision',{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({image:'A'.repeat(13*1024*1024)})});assert.equal(tooLarge.status,413);
 } finally {vision.describe=previous;}
});

test('账号扫描子进程失败时，不把以前的账号缓存冒充刷新成功',async t=>{
 const root=fixture(t),cfg=loadConfig({root,env:{}});
 fs.mkdirSync(path.join(root,'runtime/python'),{recursive:true});fs.mkdirSync(path.join(root,'bridge'),{recursive:true});
 fs.mkdirSync(cfg.paths.dataDir,{recursive:true});
 fs.writeFileSync(path.join(root,'bridge/__main__.py'),'');
 fs.writeFileSync(path.join(cfg.paths.dataDir,'accounts.json'),JSON.stringify({accounts:[{account:'old'}]}));
 fs.copyFileSync(process.execPath,path.join(root,'runtime/python/python.exe'));
 const out=await refreshWechatAccounts({config:cfg,logger:{info(){}}},3000);
 assert.equal(out.ok,false);
});

test('桥接表情包安全检查不扫描图库，且仍需要 token',async t=>{
 const app=await boot(t);app.runtime.config.features.stickers=true;
 app.runtime.stickerService.reconcile();
 const previous=stickers.categoryImages;
 stickers.categoryImages=()=>{throw Error('gate must not enumerate images');};
 try {
  const forbidden=await fetch(app.url+'/api/stickers/gate');assert.equal(forbidden.status,403);
  const res=await fetch(app.url+'/api/stickers/gate',{headers:{'x-bot-token':app.runtime.config.gateway.wechat.inboundToken}});
  assert.equal(res.status,200);const gate=await res.json();assert.equal(gate.enabled,true);assert.ok(gate.generation);assert.deepEqual(gate.jobs,[]);
 }finally {stickers.categoryImages=previous;}
});

test('未授权聊天请求返回404后立即结束，不进入模型或记忆处理',async()=>{
 const {Readable}=require('node:stream'); const {EventEmitter}=require('node:events');
 let handler,decisions=0,writes=0;
 source('src/http/routes/chat')({post(route,fn){if(route==='/api/chat')handler=fn;}});
 const req=Readable.from([Buffer.from(JSON.stringify({text:'不得处理'}))]);req.headers={};req.socket={remoteAddress:'127.0.0.1'};
 const res=new EventEmitter();res.writeHead=()=>{writes++;};res.end=()=>{};
 const runtime={gateways:new Map(),config:{persona:{}},logger:{error(){}},bot:{async decide(){decisions++;return {action:'ignore'};}}};
 await handler(runtime,req,res);
 assert.equal(writes,1);assert.equal(decisions,0);
});

test('客户端中断上传时，读请求体立即结束而不是永久等待',async()=>{
 const {EventEmitter}=require('node:events');const {readBody}=source('src/http/protocol');
 const req=new EventEmitter();const read=readBody(req);
 req.emit('data',Buffer.from('{'));req.emit('aborted');
 const result=await Promise.race([read.then(()=>false,e=>e.statusCode===400),new Promise(r=>setTimeout(()=>r(false),100))]);
 assert.equal(result,true);
});

test('非法 URL 编码返回400，特殊用户标识不能污染其他会话',async t=>{
 const app=await boot(t);const res=await fetch(app.url+'/%FF');assert.equal(res.status,400);
 const store=app.runtime.store;
 for(const uid of ['__proto__','constructor','toString']) {
  const profile=store.profile('audit',uid,'测试');assert.equal(profile.uid,uid);assert.equal(profile.count,1);
 }
 assert.equal(Object.prototype.count,undefined);assert.equal(Object.prototype.nickname,undefined);
 assert.equal(store.profile('other','normal','正常').count,1);
});

function memoryCli(t) {
  const { spawnSync } = require('node:child_process');
  const root = fixture(t);
  const data = path.join(root, 'data');
  fs.mkdirSync(data);
  fs.mkdirSync(path.join(root, 'scripts'));
  for (const file of ['src', 'scripts/memory-tool.js', 'scripts/migrate/import-4.0.js']) {
    fs.cpSync(path.join(sourceRoot, file), path.join(root, file), { recursive: true });
  }
  const script = path.join(root, 'scripts/memory-tool.js');
  const env = { ...process.env, WHALE_DATA_HOME: '', WHALE_CONFIG_HOME: '', XDG_DATA_HOME: path.join(root, 'xdg') };
  const options = { cwd: root, env, encoding: 'utf8', windowsHide: true, timeout: 10000 };
  const run = (...args) => spawnSync(process.execPath, [script, ...args], options);
  const bundle = path.join(root, 'legacy.json');
  const store = { sessions: { example: { messages: [{ text: 'synthetic', ts: 10 }], profiles: {} } } };
  fs.writeFileSync(bundle, JSON.stringify({ kind: 'whale-girl-memory', version: 1, files: { store } }));
  return { root, data, script, env, options, run, bundle, store };
}

test('命令行记忆工具忽略旧端口上的无关监听，仍可恢复和导入', async t => {
  if (pipedSpawnBlocked()) return t.skip(SKIP_REASON);
  const { data, script, options, run, bundle, store } = memoryCli(t);
  const { promisify } = require('node:util');
  const execFile = promisify(require('node:child_process').execFile);
  let probes = 0;
  const listener = require('node:net').createServer(socket => { probes++; socket.end(); });
  await new Promise((resolve, reject) => listener.once('error', reject).listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => listener.close(resolve)));
  fs.writeFileSync(path.join(data, 'server-port.txt'), String(listener.address().port));

  const restore = () => execFile(process.execPath, [script, 'restore', bundle], options);
  const first = await restore();
  assert.doesNotMatch(first.stdout, /已另存/);
  assert.match(first.stdout, /无需创建恢复前快照/);
  assert.deepEqual(JSON.parse(fs.readFileSync(path.join(data, 'store.json'), 'utf8')), store);
  const second = await restore();
  assert.match(second.stdout, /已另存/);
  assert.equal(fs.readdirSync(path.join(data, 'backups')).filter(name => name.includes('before-restore')).length, 1);
  const imported = await execFile(process.execPath, [script, 'import', bundle, '--json'], options);
  assert.equal(JSON.parse(imported.stdout).messages, 1);
  assert.match(run('info').stdout, /1 个聊天 \/ 1 条消息/);
  assert.equal(probes, 0);
});

test('命令行记忆工具按目标目录的活锁、异常锁和恢复守卫拒绝写入', t => {
  if (pipedSpawnBlocked()) return t.skip(SKIP_REASON);
  const { root, data, env, run, bundle } = memoryCli(t);
  const dataLock = source('src/memory/dataLock');
  const target = path.join(root, 'custom');
  env.WHALE_DATA_HOME = target;
  fs.mkdirSync(path.join(target, 'memory'), { recursive: true });
  const marker = path.join(target, 'memory', 'marker.txt');
  fs.writeFileSync(marker, 'protected');
  const lock = dataLock.acquire({ dataDir: target, purpose: 'server' });
  function blocked(file, code) {
    const original = fs.readFileSync(file, 'utf8');
    for (const cmd of ['backup', 'restore', 'import']) {
      const result = cmd === 'backup' ? run(cmd) : run(cmd, bundle);
      assert.equal(result.status, 1, result.stdout + result.stderr);
      assert.match(result.stderr, new RegExp('code=' + code));
      assert.equal(fs.readFileSync(file, 'utf8'), original);
      assert.equal(fs.readFileSync(marker, 'utf8'), 'protected');
      assert.deepEqual(fs.readdirSync(target).sort(), [path.basename(file), 'memory']);
      assert.deepEqual(fs.readdirSync(path.dirname(marker)), ['marker.txt']);
      assert.deepEqual(fs.readdirSync(data), []);
    }
  }
  try { blocked(lock.path, 'data_lock_busy'); } finally { lock.releaseSync(); }
  for (const [file, code] of [[dataLock.lockFile(target), 'data_lock_unknown'],
    [dataLock.recoverFile(target), 'data_lock_guard_unknown']]) {
    fs.writeFileSync(file, '{');
    blocked(file, code);
    fs.unlinkSync(file);
  }
});

test('命令行记忆工具导入预览不在空目录创建记忆，也不改写已有清单', t => {
  if (pipedSpawnBlocked()) return t.skip(SKIP_REASON);
  const { data, run, bundle } = memoryCli(t);
  const dryRun = run('import', '--dry-run', bundle, '--json');
  assert.equal(dryRun.status, 0, dryRun.stderr);
  assert.equal(JSON.parse(dryRun.stdout).messages, 1);
  assert.deepEqual(fs.readdirSync(data), []);
  const imported = run('import', bundle, '--json');
  assert.equal(imported.status, 0, imported.stderr);
  const manifest = path.join(data, 'memory', 'manifest.json');
  const before = fs.readFileSync(manifest, 'utf8');
  const preview = JSON.parse(run('import', bundle, '--dry-run', '--json').stdout);
  assert.equal(preview.messages, 0);
  assert.equal(fs.readFileSync(manifest, 'utf8'), before);
});

test('命令行记忆工具只操作指定根，--data 优先于环境变量', t => {
  if (pipedSpawnBlocked()) return t.skip(SKIP_REASON);
  const { root, data, env, run, bundle } = memoryCli(t);
  const target = path.join(root, 'custom');
  env.WHALE_DATA_HOME = target;
  for (const [dir, marker] of [[data, 'default'], [target, 'custom']]) {
    fs.mkdirSync(path.join(dir, 'memory'), { recursive: true });
    fs.writeFileSync(path.join(dir, 'memory', 'marker.txt'), marker);
  }
  const lock = source('src/memory/dataLock').acquire({ dataDir: data, purpose: 'server' });
  t.after(() => lock.releaseSync());
  const exported = path.join(root, 'out.json');
  const result = run('export', exported);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(JSON.parse(fs.readFileSync(exported, 'utf8')).files.memory['marker.txt'], 'custom');
  assert.ok(run('info').stdout.includes(path.join(target, 'memory')));
  assert.ok(run('info', '--data', 'data').stdout.includes(path.join(data, 'memory')));
  assert.match(run('restore', exported, '--data', data).stderr, /data_lock_busy/);
  for (const args of [['--data'], ['--data', ' '], ['--data', data, '--data', target]]) {
    assert.equal(run('restore', exported, ...args).status, 1);
  }
  const explicit = path.join(root, 'CLI data');
  const restored = run('restore', exported, '--data', explicit);
  assert.equal(restored.status, 0, restored.stderr);
  assert.equal(fs.readFileSync(path.join(explicit, 'memory', 'marker.txt'), 'utf8'), 'custom');
  assert.equal(run('backup', '--data', explicit).status, 0);
  const [manual] = JSON.parse(run('list', '--json', '--data', explicit).stdout);
  assert.equal(path.dirname(manual.file), path.join(explicit, 'backups'));
  const imported = run('import', bundle, '--json');
  assert.equal(imported.status, 0, imported.stderr);
  assert.equal(JSON.parse(imported.stdout).messages, 1);
  assert.equal(run('restore', exported).status, 0);
  assert.deepEqual(fs.readdirSync(path.join(target, 'memory')), ['marker.txt']);
  assert.equal(fs.readFileSync(path.join(target, 'memory', 'marker.txt'), 'utf8'), 'custom');
  const snapshots = JSON.parse(run('list', '--json').stdout);
  assert.equal(snapshots.length, 2);
  assert.ok(snapshots.every(s => path.dirname(s.file) === path.join(target, 'backups')));
  assert.equal(snapshots.find(s => s.name.includes('before-restore')).messages, 1);
  assert.equal(snapshots.find(s => s.name.includes('before-import')).messages, 0);
  assert.deepEqual(fs.readdirSync(path.join(data, 'memory')), ['marker.txt']);
  assert.equal(fs.readFileSync(path.join(data, 'memory', 'marker.txt'), 'utf8'), 'default');
  assert.equal(fs.existsSync(path.join(data, 'backups')), false);
});

test('恢复出厂在备份失败时立即停止，不执行任何删除',t=>{
 if(process.platform!=='win32')return t.skip('Windows脚本');
 const {spawnSync}=require('node:child_process');const root=fixture(t),scripts=path.join(root,'scripts');fs.mkdirSync(scripts);
 fs.mkdirSync(path.join(root,'config'));fs.writeFileSync(path.join(root,'config','config.example.json'),'{}');
 fs.writeFileSync(path.join(root,'config.json'),'KEEP-ORIGINAL');
 fs.writeFileSync(path.join(scripts,'stop-all.ps1'),'param([switch]$Quiet)\nexit 0');
 fs.copyFileSync(path.join(__dirname,'../scripts/factory-reset.ps1'),path.join(scripts,'factory-reset.ps1'));
 const harness=path.join(root,'harness.ps1');
 fs.writeFileSync(harness,'\uFEFF'+String.raw`
function Copy-Item { param($LiteralPath,$Destination,[switch]$Recurse,[switch]$Force,$ErrorAction) throw 'SIMULATED BACKUP FAILURE' }
function Remove-Item { param($LiteralPath,[switch]$Recurse,[switch]$Force,$ErrorAction) [IO.File]::WriteAllText((Join-Path $PSScriptRoot 'delete-attempted'),'yes'); throw 'MUST NOT DELETE' }
& (Join-Path $PSScriptRoot 'scripts\factory-reset.ps1') -Yes -NoStart
`,'utf8');
 const result=spawnSync('powershell.exe',['-NoProfile','-ExecutionPolicy','Bypass','-File',harness],{encoding:'utf8',windowsHide:true,timeout:10000});
 assert.notEqual(result.status,0);assert.equal(fs.existsSync(path.join(root,'delete-attempted')),false,result.stdout+result.stderr);
 assert.equal(fs.readFileSync(path.join(root,'config.json'),'utf8'),'KEEP-ORIGINAL');
});

test('恢复出厂任一删除失败必须返回非0且不能报告成功',t=>{
 if(process.platform!=='win32')return t.skip('Windows脚本');
 const {spawnSync}=require('node:child_process');
 const root=fixture(t),scripts=path.join(root,'scripts');fs.mkdirSync(scripts);
 fs.mkdirSync(path.join(root,'config'));fs.writeFileSync(path.join(root,'config','config.example.json'),'{}');
 fs.mkdirSync(path.join(root,'data'));fs.writeFileSync(path.join(root,'data','keep.txt'),'KEEP-DATA');
 fs.writeFileSync(path.join(root,'config.json'),'KEEP-CONFIG');
 fs.writeFileSync(path.join(scripts,'stop-all.ps1'),'param([switch]$Quiet)\nexit 0');
 fs.copyFileSync(path.join(__dirname,'../scripts/factory-reset.ps1'),path.join(scripts,'factory-reset.ps1'));
 const harness=path.join(root,'harness.ps1');
 fs.writeFileSync(harness,'\uFEFF'+String.raw`
 function Remove-Item {
   param($LiteralPath,[switch]$Recurse,[switch]$Force,$ErrorAction)
   if ($LiteralPath -eq (Join-Path $PSScriptRoot 'data')) { throw 'SIMULATED DELETE FAILURE' }
   Microsoft.PowerShell.Management\Remove-Item -LiteralPath $LiteralPath -Recurse:$Recurse -Force:$Force -ErrorAction:$ErrorAction
 }
 & (Join-Path $PSScriptRoot 'scripts\factory-reset.ps1') -Yes -NoStart
 `,'utf8');
 const result=spawnSync('powershell.exe',['-NoProfile','-ExecutionPolicy','Bypass','-File',harness],{encoding:'utf8',windowsHide:true,timeout:10000});
 assert.notEqual(result.status,0,result.stdout+result.stderr);
 assert.equal(fs.readFileSync(path.join(root,'data','keep.txt'),'utf8'),'KEEP-DATA');
 assert.equal(fs.readFileSync(path.join(root,'config.json'),'utf8'),'KEEP-CONFIG');
 assert.doesNotMatch(result.stdout+result.stderr,/已恢复出厂：和刚解压时一样/);
 assert.match(result.stdout+result.stderr,/重置未完成/);
});

test('恢复出厂在数据锁持有进程仍存活时拒绝删除',t=>{
 if(process.platform!=='win32')return t.skip('Windows脚本');
 const {spawnSync}=require('node:child_process');
 const root=fixture(t),scripts=path.join(root,'scripts'),data=path.join(root,'data');fs.mkdirSync(scripts);fs.mkdirSync(data);
 fs.mkdirSync(path.join(root,'config'));fs.writeFileSync(path.join(root,'config','config.example.json'),'{}');
 fs.writeFileSync(path.join(data,'keep.txt'),'KEEP-LOCKED-DATA');
 fs.writeFileSync(path.join(data,'.data.lock'),JSON.stringify({
   version:1,token:'fixture-token',pid:process.pid,startedAt:Date.now(),host:os.hostname(),purpose:'server'
 }));
 fs.writeFileSync(path.join(scripts,'stop-all.ps1'),'param([switch]$Quiet)\nexit 0');
 fs.copyFileSync(path.join(__dirname,'../scripts/factory-reset.ps1'),path.join(scripts,'factory-reset.ps1'));
 const result=spawnSync('powershell.exe',['-NoProfile','-ExecutionPolicy','Bypass','-File',path.join(scripts,'factory-reset.ps1'),'-Yes','-NoStart'],{
   encoding:'utf8',windowsHide:true,timeout:10000,cwd:root
 });
 assert.notEqual(result.status,0,result.stdout+result.stderr);
 assert.equal(fs.readFileSync(path.join(data,'keep.txt'),'utf8'),'KEEP-LOCKED-DATA');
 assert.match(result.stdout+result.stderr,/无法确认数据目录锁已释放/);
 assert.doesNotMatch(result.stdout+result.stderr,/已恢复出厂：和刚解压时一样/);
});

test('恢复出厂缺少出厂配置时在删除前取消',t=>{
 if(process.platform!=='win32')return t.skip('Windows脚本');
 const {spawnSync}=require('node:child_process');
 const root=fixture(t),scripts=path.join(root,'scripts'),data=path.join(root,'data');fs.mkdirSync(scripts);fs.mkdirSync(data);
 fs.writeFileSync(path.join(data,'keep.txt'),'KEEP-WITHOUT-EXAMPLE');
 fs.writeFileSync(path.join(scripts,'stop-all.ps1'),'\uFEFFparam([switch]$Quiet)\nexit 0','utf8');
 fs.copyFileSync(path.join(__dirname,'../scripts/factory-reset.ps1'),path.join(scripts,'factory-reset.ps1'));
 const result=spawnSync('powershell.exe',['-NoProfile','-ExecutionPolicy','Bypass','-File',path.join(scripts,'factory-reset.ps1'),'-Yes','-NoStart'],{
   encoding:'utf8',windowsHide:true,timeout:10000,cwd:root
 });
 assert.notEqual(result.status,0,result.stdout+result.stderr);
 assert.equal(fs.readFileSync(path.join(data,'keep.txt'),'utf8'),'KEEP-WITHOUT-EXAMPLE');
 assert.match(result.stdout+result.stderr,/删除任何数据前已取消/);
});

test('Windows PowerShell 诊断脚本保留 UTF-8 BOM，PS5.1 中文提示不按 ANSI 误读',()=>{
 for(const file of ['scripts/factory-reset.ps1','scripts/stop-all.ps1']) {
  const bytes=fs.readFileSync(path.join(__dirname,'..',file));
  assert.deepEqual([...bytes.subarray(0,3)],[0xEF,0xBB,0xBF],file+' 缺少 UTF-8 BOM');
 }
});

test('记忆v2停止准备接口只返回结果，要求本机令牌且拒绝未保存状态',async t=>{
 const app=await boot(t);const route=app.url+'/api/runtime/prepare-stop';
 assert.equal((await fetch(route,{method:'POST',headers:{'content-type':'application/json'},body:'{}'})).status,403);
 const headers={'content-type':'application/json','x-bot-token':app.runtime.config.gateway.wechat.inboundToken};
 app.runtime.store.appendMessage('private-test',{role:'user',text:'不应出现在响应里'});
 const res=await fetch(route,{method:'POST',headers,body:'{}'});assert.equal(res.status,200);assert.deepEqual(await res.json(),{ok:true});
 const chat=[...app.runtime.store.chatStore.chats.values()][0];
 const write=fs.writeFileSync;
 fs.writeFileSync=function(file,...args){if(String(file).startsWith(path.join(chat.dir,'meta.json')))throw Error('SIMULATED META WRITE FAILURE');return write.call(this,file,...args);};
 try {
  app.runtime.store.chatStore.saveMeta(chat,{immediate:true});
  assert.equal((await fetch(route,{method:'POST',headers,body:'{}'})).status,503);
 }finally{fs.writeFileSync=write;}
 assert.equal((await fetch(app.url+'/api/memory/export')).status,404);
});
