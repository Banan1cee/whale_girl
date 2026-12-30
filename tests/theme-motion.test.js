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
  await panel.update({frozen:true});
  assert.equal(calls.at(-1).params.frozen,true);
  await panel.update({frozen:false});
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
  console.log('Theme panel staging, commit, disposal and cancellation passed');
}
main().catch(error=>{console.error(error);process.exitCode=1;});
