'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { GroupIdle } = require('../src/services/groupIdle');
function fixture(t) {
  const dir=fs.mkdtempSync(path.join(os.tmpdir(),'whale-idle-'));
  t.after(()=>fs.rmSync(dir,{recursive:true,force:true}));
  let now=Date.parse('2026-12-08T12:00:00Z');
  const runtime={config:{paths:{dataDir:dir},env:{timezone:'UTC'},care:{enabled:false,onlyMaster:true},groupIdle:{enabled:true,groups:['a@chatroom','b@chatroom'],silenceMinutes:60,cooldownMinutes:120,maxPerDay:2,windows:['09:00-23:00']}},contacts:new Map(),llm:{isMock:true},store:{messages:()=>[]},logger:{warn(){}}};
  const make=()=>new GroupIdle(runtime,{clock:()=>now});
  const activity=(chat='a@chatroom',age=60)=>({chat,latestId:'shard:1:1',lastMessageAt:now-age*60000,lastHumanAt:now-age*60000,observedAt:now});
  return {runtime,make,activity,get now(){return now;},advance:ms=>now+=ms};
}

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
