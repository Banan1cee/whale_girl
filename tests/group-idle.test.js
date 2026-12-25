'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const {GroupIdle, settings} = require('../src/services/groupIdle');
const {careForChat} = require('../src/services/careChat');
const {careTargets} = require('../src/services/care');
const {loadConfig} = require('../src/infra/config');
const {computeTrigger} = require('../src/core/trigger');
const features = require('../src/infra/features');
const {validate} = require('../src/infra/configSchema');
function fixture(t) {
  const dir=fs.mkdtempSync(path.join(os.tmpdir(),'whale-idle-'));
  t.after(()=>fs.rmSync(dir,{recursive:true,force:true}));
  let now=Date.parse('2026-12-08T12:00:00Z');
  const runtime={config:{paths:{dataDir:dir},env:{timezone:'UTC'},care:{enabled:false,onlyMaster:true},groupIdle:{enabled:true,groups:['a@chatroom','b@chatroom'],silenceMinutes:60,cooldownMinutes:120,maxPerDay:2,windows:['09:00-23:00']}},contacts:new Map(),llm:{isMock:true},store:{messages:()=>[]},logger:{warn(){}}};
  const make=()=>new GroupIdle(runtime,{clock:()=>now});
  const activity=(chat='a@chatroom',age=60)=>({chat,latestId:'shard:1:1',lastMessageAt:now-age*60000,lastHumanAt:now-age*60000,observedAt:now});
  return {runtime,make,activity,get now(){return now;},advance:ms=>now+=ms};
}
test('disabled/empty/unselected groups and invalid observations never prepare',t=>{
  const f=fixture(t),s=f.make();
  assert.equal(s.prepare([f.activity('other@chatroom')]).due,false);
  for(const patch of [{observedAt:f.now-90001},{observedAt:f.now+5001},{lastHumanAt:0},{lastHumanAt:NaN},{lastMessageAt:f.now+6000},{latestId:''}])
    assert.equal(s.prepare([{...f.activity(),...patch}]).due,false);
  f.runtime.config.groupIdle.groups=[];assert.equal(s.prepare([f.activity()]).due,false);
  f.runtime.config.groupIdle.groups=['a@chatroom'];f.runtime.config.groupIdle.enabled=false;
  assert.equal(s.prepare([f.activity()]).due,false);
});
test('exact silence threshold; once per human epoch survives restart and midnight',t=>{
  const f=fixture(t),s=f.make(),a=f.activity();
  assert.equal(s.prepare([f.activity('a@chatroom',59)]).due,false);
  const p=s.prepare([a]);assert.equal(p.due,true);
  assert.equal(s.prepare([a]).due,false,'single pending ticket');
  assert.equal(s.claim(p.ticket,a),true);assert.equal(s.claim(p.ticket,a),false);
  f.advance(86400000);a.observedAt=f.now;
  assert.equal(f.make().prepare([a]).due,false,'no new human, even next day');
  assert.equal(f.make().prepare([f.activity()]).due,true,'new human epoch resets');
});
test('any new message cancels ticket; recent bot speech resets silence',t=>{
  const f=fixture(t),s=f.make(),a=f.activity(),p=s.prepare([a]);
  assert.equal(s.claim(p.ticket,{...a,latestId:'shard:2:2'}),false);
  assert.equal(s.prepare([{...a,lastMessageAt:f.now-1000}]).due,false);
});
test('claim rechecks disable, selection, mute, whitelist, windows and expiry',t=>{
  for(const mutate of [f=>f.runtime.config.groupIdle.enabled=false,f=>f.runtime.config.groupIdle.groups=[],f=>f.runtime.config.group={mutedGroups:['*']},f=>f.runtime.config.wechat={whitelistOnly:true},f=>f.runtime.config.groupIdle.windows=['01:00-02:00'],f=>f.advance(120000)]) {
    const f=fixture(t),s=f.make(),a=f.activity(),p=s.prepare([a]);mutate(f);a.observedAt=f.now;
    assert.equal(s.claim(p.ticket,a),false);
  }
});
test('per-group cooldown and daily cap, timezone rollover and overnight windows',t=>{
  const f=fixture(t),s=f.make();
  const consume=chat=>{const a=f.activity(chat),p=s.prepare([a]);assert.equal(p.due,true);assert.equal(s.claim(p.ticket,a),true);};
  consume('a@chatroom');consume('b@chatroom');
  f.advance(61*60000);assert.equal(s.prepare([f.activity('a@chatroom',60)]).due,false,'cooldown');
  f.advance(60*60000);consume('a@chatroom');
  f.advance(121*60000);assert.equal(s.prepare([f.activity()]).due,false,'daily cap');
  f.runtime.config.env.timezone='Asia/Shanghai';f.runtime.config.groupIdle.windows=['22:00-04:00'];
  f.advance(121*60000);consume('a@chatroom');
});
test('feature override cancels in-flight work; private care settings do not gate group idle',t=>{
  const f=fixture(t),s=f.make(),a=f.activity();
  const p=s.prepare([a]);assert.equal(p.due,true);
  features.disable(f.runtime.config,'proactiveCare',{id:'fixture',instanceId:'1'},()=>true);
  assert.equal(s.claim(p.ticket,a),false);
});
test('malformed state and failed durable write fail closed',t=>{
  const f=fixture(t);fs.writeFileSync(path.join(f.runtime.config.paths.dataDir,'group-idle-state.json'),'{bad');
  assert.equal(f.make().prepare([f.activity()]).due,false);
  fs.writeFileSync(path.join(f.runtime.config.paths.dataDir,'group-idle-state.json'),JSON.stringify({'a@chatroom':null}));
  assert.equal(f.make().prepare([f.activity()]).due,false);
  fs.unlinkSync(path.join(f.runtime.config.paths.dataDir,'group-idle-state.json'));
  const s=f.make(),a=f.activity(),p=s.prepare([a]);
  fs.mkdirSync(path.join(f.runtime.config.paths.dataDir,'group-idle-state.json.tmp'));
  assert.throws(()=>s.claim(p.ticket,a));
  assert.equal(s.claim(p.ticket,a),false);
});
test('group generation reads only group context, uses group instructions and safe fallback',async t=>{
  const f=fixture(t),keys=[];let prompt;
  f.runtime.store={messages:key=>{keys.push(key);return [{role:'user',name:'群友',text:'测试天气'}];},recentCareMessages:()=>[]};
  f.runtime.llm={complete:async p=>{prompt=p;return '大家最近看到了什么有意思的事情？';}};
  const result=await careForChat(f.runtime,'a@chatroom',{groupIdle:true});
  assert.equal(result.mock,false);assert.deepEqual(keys,['wechat:g:a@chatroom']);
  assert.match(prompt.system,/面向整个群/);assert.match(prompt.system,/没有人刚刚@你/);
  f.runtime.llm.isMock=true;
  assert.equal((await careForChat(f.runtime,'a@chatroom',{groupIdle:true})).text,'大家今天有没有碰到什么有意思的事？');
});
test('group config validates IDs, numeric bounds and time windows',()=>{
  for(const groupIdle of [{groups:['friend']},{groups:Array(21).fill('a@chatroom')},{silenceMinutes:4},{maxPerDay:0},{windows:['25:00-26:00']}])
    assert.ok(validate({groupIdle}).length);
  assert.equal(validate({groupIdle:{enabled:true,groups:['a@chatroom'],silenceMinutes:60,maxPerDay:2,windows:['22:00-08:00']}}).length,0);
  assert.equal(settings({groupIdle:{enabled:true}}).enabled,true);
});
test('legacy timed care skips selected idle groups',t=>{
  const f=fixture(t);Object.assign(f.runtime.config.care,{enabled:true,onlyMaster:false,allowGroups:true,whitelist:['a@chatroom','b@chatroom']});
  f.runtime.config.groupIdle.groups=['a@chatroom'];f.runtime.config.groupIdle.enabled='true';
  assert.deepEqual(careTargets(f.runtime.config).map(x=>x.wxid),['b@chatroom']);
});
test('interjection selection restricts probability only; mentions remain available',t=>{
  const f=fixture(t);const cfg=loadConfig({root:f.runtime.config.paths.dataDir,env:{}});
  Object.assign(cfg.group,{freeChat:true,freeChatChance:1,freeChatGroups:['a@chatroom'],cooldownSec:0});
  const bot={config:cfg,rng:()=>0,store:{messages:()=>[]}};
  function call(chat,atMe=false){return computeTrigger(bot,{msg:{chatId:chat,senderId:'peer',text:'今天好热',chatType:'group'},atMe,clean:{text:'今天好热'},isGroup:true,state:{},nowMs:f.now,isMaster:false,key:'wechat:g:'+chat});}
  assert.equal(call('b@chatroom').reason,'outside_interjection_groups');
  assert.equal(call('a@chatroom').wake,true);
  assert.equal(call('b@chatroom',true).wake,true);
  cfg.group.freeChatGroups=[];assert.equal(call('b@chatroom').wake,true);
});
const {Readable}=require('node:stream');
function handlers() {
  const h=new Map();require('../src/http/routes/care')({post:(p,f)=>h.set(p,f),get(){}});return h;
}
async function request(h,r,url,body,token='fixture') {
  const req=Readable.from([Buffer.from(JSON.stringify(body))]);req.headers={'x-bot-token':token};
  const result={};await h.get(url)(r,req,{writeHead:code=>result.code=code,end:text=>result.body=JSON.parse(text)});
  return result;
}
test('HTTP bridge authentication, group generation and claim replay protection',async t=>{
  const f=fixture(t),r=f.runtime,h=handlers();
  r.gateways=new Map([['wechat',{verifyToken:req=>req.headers['x-bot-token']==='fixture'}]]);
  const now=Date.now();r.config.groupIdle.windows=['00:00-24:00'];
  const a={...f.activity(),lastMessageAt:now-3600001,lastHumanAt:now-3600001,observedAt:now};
  assert.equal((await request(h,r,'/api/wechat/group-idle/prepare',{activities:[a]},'wrong')).code,403);
  const p=await request(h,r,'/api/wechat/group-idle/prepare',{activities:[a]});
  assert.equal(p.body.due,true);assert.match(p.body.text,/大家/);
  assert.equal((await request(h,r,'/api/wechat/group-idle/claim',{ticket:p.body.ticket,activity:a},'wrong')).code,403);
  const claim=()=>request(h,r,'/api/wechat/group-idle/claim',{ticket:p.body.ticket,activity:a});
  assert.equal((await claim()).body.allowed,true);
  assert.equal((await claim()).body.allowed,false);
});
