'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

async function main() {
  const sdk=fs.readFileSync(path.join(__dirname,'../launcher_flutter/lib/data/theme/theme_sdk.dart'),'utf8');
  const calls=[], ticks=new Map();
  let seq=0;
  class Element {
    isConnected=true;
    closest(){return null;}
    getBoundingClientRect(){return {left:10,top:10,right:990,bottom:590};}
  }
  class Observer { observe(){} disconnect(){} }
  const ctx=vm.createContext({
    innerWidth:1000,innerHeight:600,HTMLElement:Element, ResizeObserver:Observer,MutationObserver:Observer,
    window:{addEventListener(){},removeEventListener(){}},document:{querySelector:()=>null},
    getComputedStyle:()=>({visibility:'visible'}),setTimeout,clearTimeout,
    requestAnimationFrame:cb=>{ticks.set(++seq,cb);return seq;},
    cancelAnimationFrame:id=>ticks.delete(id),
    call:async(method,params)=>{calls.push({method,params});}
  });
  const api=vm.runInContext(sdk.split('// <feature-sdk>')[1].split('// </feature-sdk>')[0]+'\nfeatureApi',ctx);
  const tick=async(time=0)=>{
    const tasks=[...ticks.values()];
    ticks.clear();
    for(const cb of tasks)cb(time);
    await new Promise(resolve=>setImmediate(resolve));
  };
  for (const fps of [29,481,30.5]) assert.throws(()=>api.animate(()=>{},{fps}),{code:'INVALID_PARAMS'});
  for (const fps of [30,60,120,240,480]) {
    const values=[];
    api.animate(t=>values.push(t),{ms:1000,fps});
    for(let i=0;i<=480;i++)await tick(i*1000/480);
    assert.equal(values.length,fps+1);
    assert.equal(values.at(-1),1);
    assert.equal(calls.length,0);
  }
  const cancel=api.animate(()=>{throw new Error('cancelled frame');});
  cancel();await tick();
  const motion={ms:300,frames:[[0,.1,.98,0],[0,0,1,1]],reflow:[0,1]};
  const mount=()=>api.prepare(new Element(),'persona.profile',{motion});
  const pending=await mount();
  assert.equal(calls[0].params.staged,true);
  const reveal=pending.commit();
  await tick();
  assert.equal(calls.length,1);
  await tick();
  const panel=await reveal;
  assert.equal(calls.length,2);
  assert.equal(calls[1].params.staged,undefined);
  assert.equal(calls[1].params.motion,motion);
  await assert.rejects(pending.commit(),{code:'FEATURE_INACTIVE'});
  await panel.freeze();
  assert.equal(calls.at(-1).params.frozen,true);
  await panel.resume();
  await panel.dispose();
  const stale=await mount();
  const stopped=assert.rejects(stale.commit(()=>false),{code:'FEATURE_CANCELLED'});
  await tick();await tick();await stopped;
  assert.equal(calls.at(-1).method,'features.dismiss');
  const cancelled=await mount();
  await cancelled.cancel();
  await cancelled.cancel();
  assert.equal(ticks.size,0);
  await assert.rejects(api.profile(3001),{code:'INVALID_PARAMS'});
  // 事务按发起顺序切换。预取同一目录只走一次桥接，切换用主题自己的渲染函数。
  const book=[{id:'persona.profile',page:'persona',actions:['save']},
    {id:'settings.api.chat',page:'settings',actions:['test']}];
  let catalogReads=0;
  ctx.call=async(method,params)=>{
    if(method==='features.list'){catalogReads++;return book;}
    if(method==='features.profile')return {frames:3,totalP95Ms:20};
    throw new Error('unexpected '+method);
  };
  const [persona,settings]=await Promise.all([
    api.pages.prepare('persona.profile'),api.pages.prepare('settings.api.chat')
  ]);
  assert.equal(catalogReads,1);
  assert.ok(Object.isFrozen(persona.entry.actions));
  const visible=[];
  const a=api.render.begin(), b=api.render.begin();
  await assert.rejects(a.prepare('persona.profile'),{code:'FEATURE_CANCELLED'});
  const model=await b.prepare('settings.api.chat');
  assert.equal(model.entry.page,'settings');
  b.commit(view=>visible.push(view.entry.id));
  assert.deepEqual(visible,['settings.api.chat']);
  assert.throws(()=>b.commit(()=>{}),{code:'FEATURE_CANCELLED'});
  const c=api.render.begin();
  await c.prepare('persona.profile');
  c.cancel();
  assert.throws(()=>c.commit(()=>{}),{code:'FEATURE_CANCELLED'});
  await assert.rejects(api.pages.prepare('unknown'),{code:'INVALID_PARAMS'});
  persona.release();
  assert.throws(()=>persona.activate(()=>{}),{code:'FEATURE_INACTIVE'});
  settings.activate(entry=>visible.push(entry.id));
  assert.equal(visible.length,2);
  const stage=api.render.createStage();
  const staleLoad=stage.begin();
  let loaded;
  const late=staleLoad.prepare('persona.profile',{load:()=>new Promise(resolve=>{loaded=resolve;})});
  await tick();
  const fresh=stage.begin();
  loaded(1);
  await assert.rejects(late,{code:'FEATURE_CANCELLED'});
  await fresh.prepare('settings.api.chat',{load:()=>2});
  assert.equal(fresh.commit(page=>page.data),2);
  const measure=api.profile(300);
  await tick(1);await tick(10);
  const report=await measure;
  assert.equal(report.frames,3);
  assert.equal(typeof report.webP99Ms,'number');
  assert.equal(ticks.size,0);
  console.log('Theme panel staging, commit, disposal and cancellation passed');
}
main().catch(error=>{console.error(error);process.exitCode=1;});
