'use strict';
// Whalehaus 使用网页表单。SDK 只提供业务投影和原生业务操作，不决定页面布局。
window.createWhaleWorkspace = function createWhaleWorkspace(ui) {
  const {sdk,el,button,icon,toast,controls,fields,style,issue,app,play,smooth} = ui;
  const stage = sdk.render.createStage();
  const drafts = new Map();
  const muted = value => el('p','sheet-note',value);
  const sectionFor = entry => window.WhalePages[entry.page]?.sections[entry.id] || {};
  const listOf = value=>Array.isArray(value)?value:[];
  function act(text,fn,variant='') {
    const b=button('sheet-button '+variant,text);
    b.addEventListener('click',()=>Promise.resolve().then(fn).catch(error=>{
      if(error?.code!=='USER_CANCELLED' && error?.code!=='FEATURE_CANCELLED')toast(issue(error));
    }));
    return b;
  }
  function section(root,title,...nodes){
    const box=el('section','sheet-block');
    if(title)box.append(el('h3','sheet-title',title));
    box.append(...nodes);
    root.append(box);
    return box;
  }
  function indicators(root,values,specs){
    const strip=el('dl','readouts');
    for(const [key,title,on='已启用',off='未启用'] of specs || []){
      const value=values?.[key];
      if(value==null || value==='')continue;
      const name=typeof value==='boolean'?(value?on:off):String(value);
      strip.append(el('div','',el('dt','',title),el('dd',value===true?'affirm':'',name)));
    }
    if(strip.childElementCount)root.append(strip);
  }
  function labelButton(text,iconId,onClick){
    const b=act(text,onClick,'text-link');
    b.prepend(icon(iconId));
    return b;
  }

  // 单次只传发生变化的字段。草稿随页面保存在内存，并与预设和初始值绑定。
  function editor(state,root,specs,values,write,scope='') {
    if(!specs.length)return;
    const {id}=state;
    const signature=JSON.stringify([scope,specs.map(f=>[f.path,values[f.path]])]);
    const key=id+'|'+scope;
    const remembered=drafts.get(key);
    const stale=remembered && remembered.signature!==signature;
    const inputs=new Map(), form=el('form','sheet-form');
    const bar=el('div','sheet-save'), note=el('span','sheet-note');
    const message=el('p','sheet-issue');
    message.setAttribute('role','status');
    message.hidden=true;
    const save=button('sheet-button major','保存更改');
    save.type='submit';
    const reset=()=>{drafts.delete(key);state.refresh();};
    const undo=act('撤销修改',reset);
    const current=f=>{
      const input=inputs.get(f.path);
      if(f.kind==='bool')return input.checked;
      if(f.options?.length)return f.options[input.selectedIndex]?.value;
      if(input.type==='number')return input.value===''?null:input.valueAsNumber;
      return input.value;
    };
    const patch=()=>{
      const result={};
      for (const f of specs){
        const value=current(f);
        const base=values[f.path]??(f.kind==='bool'?false:inputs.get(f.path).type==='number'?null:'');
        if(value!==base)result[f.path]=value;
      }
      return result;
    };
    const mountValue=(f,input,value)=>{
      if(f.kind==='bool')input.checked=value===true;
      else if(f.options?.length)input.selectedIndex=f.options.findIndex(o=>o.value===value);
      else input.value=value??'';
    };
    for(const f of specs){
      const label=el('label','sheet-field');
      const input=el(f.kind==='textarea'?'textarea':f.options?.length?'select':'input','sheet-input');
      const title=el('span','field-caption',f.label,f.unit?el('small','',f.unit):null);
      input.name=f.path;
      input.dataset.field=f.path;
      input.autocomplete='off';
      input.setAttribute('aria-label',f.label);
      if(f.kind==='bool'){
        input.type='checkbox';
        input.setAttribute('role','switch');
        label.classList.add('sheet-toggle');
      }else if(f.options?.length){
        for (const opt of f.options){
          const option=el('option','',opt.label);
          option.value=String(opt.value);
          input.append(option);
        }
      }else if(f.kind==='textarea'){
        input.rows=f.rows;
      }else if(f.kind==='text'||f.kind==='time'){
        input.type=f.kind;
      }else {
        input.type='number';
        if(f.min!=null)input.min=String(f.min);
        if(f.max!=null)input.max=String(f.max);
        input.step=f.integer?'1':String(f.step??'any');
        if(f.min!=null&&f.max!=null)input.placeholder=f.min+' – '+f.max;
      }
      if(f.maxLength)input.maxLength=f.maxLength;
      if(f.wide||f.kind==='textarea')label.classList.add('wide');
      const local=!stale && remembered && Object.hasOwn(remembered.changes,f.path);
      mountValue(f,input,local?remembered.changes[f.path]:values[f.path]);
      inputs.set(f.path,input);
      label.append(title,input);
      if(f.hint)label.append(el('small','field-tip',f.hint));
      form.append(label);
    }
    function update(e){
      const toggled=e?.target;
      const set=(name,checked)=>{if(inputs.has(name))inputs.get(name).checked=checked;};
      if(id==='moments.publish'){
        if(toggled?.name==='enabled'&&toggled.checked)set('featureEnabled',true);
        if(toggled?.name==='featureEnabled'&&!toggled.checked)set('enabled',false);
      }
      if(id==='stickers.rules'){
        const disabled=inputs.get('sticker.mode').value!=='smart';
        inputs.get('sticker.fallback').disabled=disabled;
        if(disabled&&toggled?.name==='sticker.mode')set('sticker.fallback',false);
      }
      for(const f of specs){
        const when=f.visibleWhen;
        if(!when?.field||!inputs.has(when.field))continue;
        const origin=specs.find(spec=>spec.path===when.field);
        const visible=Object.hasOwn(when,'equals')?current(origin)===when.equals:current(origin)!==when.notEquals;
        inputs.get(f.path).closest('label').hidden=!visible;
      }
      const changes=patch(), count=Object.keys(changes).length;
      if(count)drafts.set(key,{signature,changes});
      else if(!stale || e)drafts.delete(key);
      save.disabled=undo.disabled=!count;
      note.textContent=count?count+' 项更改尚未保存':'';
      state.dirty=!!count;
      message.hidden=true;
    }
    form.addEventListener('input',update);
    form.addEventListener('change',update);
    form.addEventListener('submit',async event=>{
      event.preventDefault();
      if(!state.active() || save.disabled || state.writing || !form.reportValidity())return;
      const changes=patch();
      if(Object.values(changes).some(v=>v==null || (typeof v==='number'&&!Number.isFinite(v)))){
        message.textContent='请补全修改的数值。';message.hidden=false;return;
      }
      if(id==='moments.publish' && changes.enabled===true)changes.featureEnabled=true;
      form.inert=state.writing=true;
      try {
        await write(changes);
        drafts.delete(key);
        state.dirty=false;
        if(state.active()){
          toast('更改已保存');
          state.refresh();
        }
      } catch(error){
        if(!state.active())return;
        message.textContent=['PERMISSION_DENIED','USER_CANCELLED'].includes(error?.code)?'未保存。你的输入已保留。':
          '保存未完成。请检查输入范围和当前连接，草稿已保留。';
        message.hidden=false;
      } finally {form.inert=state.writing=false;}
    });
    if(stale){
      const warning=el('div','sheet-notice','这组设置已有更新。');
      warning.append(act('恢复之前的草稿',()=>{
        for(const f of specs)if(Object.hasOwn(remembered.changes,f.path))mountValue(f,inputs.get(f.path),remembered.changes[f.path]);
        warning.remove();update({});}),act('保留最新值',()=>{drafts.delete(key);warning.remove();}));
      root.append(warning);
    }
    update();
    bar.append(save,undo,note);
    form.append(message,bar);
    state.submit=()=>form.requestSubmit();
    state.reset=reset;
    section(root,sectionFor(state.entry).formTitle||'参数设置',form);
  }

  async function fetchData(entry,signal,ready) {
    const {id,page}=entry, data={}, failed=[];
    const jobs=[];
    const get=(key,load)=>jobs.push(Promise.resolve().then(load).then(v=>data[key]=v,e=>{
      if(!signal.aborted)failed.push({key,error:e});
    }));
    get('model',async()=>{
      await ready;
      return sdk.pages.describe(id,{signal});
    });
    if(sectionFor(entry).extra)get('extra',async()=>{
      await ready;
      return sdk.pages.fields(id);
    });
    window.WhalePages[page]?.load?.({id, sdk, get, fields, data});
    await Promise.all(jobs);
    return {data,failed};
  }

  function render(state,root,{data,failed}){
    const {entry,id}=state;
    const model=state.model=data.model||{actions:[],summary:{},items:[]};
    const body=el('div','sheet-body');
    const spec=sectionFor(entry);
    if(spec.description)body.append(muted(spec.description));
    indicators(body,model.summary,spec.overview);
    if(data.extra){
      const values=Object.fromEntries(data.extra.map(f=>[f.path,f.value]));
      editor(state,body,data.extra,values,patch=>sdk.pages.update(id,patch));
    }
    window.WhalePages[entry.page]?.render({
      id, state, body, model, data, sdk, app, el, icon, act, section, editor,
      indicators, muted, labelButton, controls, listOf, toast, issue,
      open:ui.open, caps:ui.caps, getStatus:ui.getStatus, runRuntime:ui.runRuntime
    });
    const ops=el('div','sheet-ops');
    const featured=ui.caps.featuresInvoke ? spec.primary?.[0] : null;
    const actions=new Set(spec.actions || []);
    if(!featured && spec.primary)actions.add(spec.primary[0]);
    for(const key of actions) {
      if(key===featured)continue;
      const command=model.actions.find(op=>op.action===key);
      if(command)ops.append(state.actionButton(command));
    }
    if(ops.childElementCount) {
      const gallery=body.querySelector('.tile-grid');
      if(gallery)gallery.before(ops);
      else body.append(ops);
    }
    if(failed.length){
      const error=failed[0].error;
      const warning=el('div','sheet-notice',el('span','',issue(error)),act('重新读取',()=>state.refresh()));
      warning.setAttribute('role','status');
      body.append(warning);
    }
    // 只有需要补充受保护操作或原生详情时才提供入口。每个分区可独立命名。
    const extra=entry.actions.some(key=>key!==featured&&!actions.has(key)&&!spec.handled?.includes(key)&&
      !['save','discard','refresh'].includes(key));
    if(spec.editor || extra || !body.childElementCount || failed.length) {
      const title=spec.editor || ('打开'+entry.label+'详情');
      const edit=labelButton(title,'open',()=>state.trusted());
      body.append(el('footer','sheet-footer',edit));
    }
    root.replaceChildren(body);
    if(state.focusPath){
      const el=Array.from(body.querySelectorAll('[data-field]')).find(input=>input.dataset.field===state.focusPath);
      if(el){
        el.focus({preventScroll:true});
        el.scrollIntoView({block:'center',behavior:smooth()?'smooth':'instant'});
      }
    }
  }

  let current = null;
  function show(slot,entry,{ready,focusPath,direction=1}={}){
    current?.dispose();
    const controller=new AbortController();
    const active=()=>!controller.signal.aborted && slot.isConnected;
    const id=entry.id;
    const state=current={
      id,entry,slot,focusPath,active,writing:false,dirty:false,busy:false,
      model:{actions:[]},
      invoke:async (key,target)=>{
        if(!active()||state.busy||state.writing)return;
        if(key==='save'&&state.submit)return state.submit();
        if(key==='discard'&&state.reset)return state.reset();
        const command=state.model.actions.find(item=>item.action===key);
        if(!command){
          if(key==='refresh')return state.refresh();
          return state.trusted();
        }
        if(command.editor)return state.trusted(command.enabled?key:null);
        if(!command.enabled)throw Object.assign(new Error(),{code:'FEATURE_UNAVAILABLE'});
        state.busy=true;
        try{
          await sdk.pages.execute(id,key,target);
          if(active())state.refresh();
        }finally{state.busy=false;}
      },
      actionButton(command){
        const b=act(command.label,()=>state.invoke(command.action));
        b.dataset.command=command.action;
        b.disabled=!command.enabled && !(state.submit && ['save','discard'].includes(command.action));
        return b;
      },
      async trusted(key,path){
        if(!active()||state.busy||state.writing)return;
        state.busy=true;
        try{
          const dialog=path?await sdk.settings.openField(path,style()):
            key?await sdk.features.run(id,key,style()):await sdk.features.open(id,style());
          await dialog.closed;
        } finally{
          state.busy=false;
          if(active())state.refresh();
        }
      },
      refresh:()=>{if(active())return show(slot,entry,{direction:0}).loaded;},
      dispose(){
        controller.abort();
        state.cleanup?.();
        clearTimeout(state.timer);
        if(current===state){current=null;ui.changed(null);stage.cancel();}
      }
    };
    ui.changed(state);
    const signal=controller.signal;
    const tx=stage.begin();
    const left=slot.firstElementChild;
    const skeleton=el('div','sheet-placeholder',el('span'),el('span'),el('span'));
    skeleton.setAttribute('aria-label','正在加载'+entry.label);
    slot.setAttribute('aria-busy','true');
    if(left && direction && smooth()){
      left.inert=true;
      const exit=play(left,[{opacity:1,transform:'none'},
        {opacity:0,transform:'translate3d('+(-direction*18)+'px,0,0)'}],140);
      exit.finished.then(()=>{
        if(active() && slot.firstElementChild===left)slot.replaceChildren(skeleton);
      }).catch(()=>{});
    }else if(direction)slot.replaceChildren(skeleton);
    else if(left)left.inert=true;
    const commit=(data,transition)=>{
      if(!active())return;
      const offset=slot.scrollTop;
      state.cleanup?.();
      state.submit=state.reset=state.cleanup=state.updateRuntime=null;
      state.dirty=false;
      render(state,slot,data);
      if(!focusPath)slot.scrollTop=transition?0:offset;
      slot.removeAttribute('aria-busy');
      if(smooth()&&transition)play(slot.firstElementChild,[
        {opacity:.28,transform:'translate3d('+(direction*30)+'px,7px,0) scale(.993)'},
        {opacity:1,transform:'none'}],275);
    };
    const settle=(payload,n=0)=>{
      if(!payload.data.model?.loading||n>=6||!active())return;
      state.timer=setTimeout(async()=>{
        if(!active()||state.busy)return;
        try {
          const model=await sdk.pages.describe(id,{signal});
          if(!active()||state.busy)return;
          payload.data.model=state.model=model;
          if(!model.loading){
            if(['plugins','themes'].includes(entry.page)&&!state.dirty)commit(payload,false);
            else for(const b of slot.querySelectorAll('[data-command]')){
              const action=model.actions.find(a=>a.action===b.dataset.command);
              b.disabled=!action?.enabled;
              if(action)b.textContent=action.label;
            }
          } else settle(payload,n+1);
        }catch{ /* 后续由用户刷新。 */ }
      },Math.min(1200,120*2**n));
    };
    state.loaded=tx.prepare(id,{signal,load:()=>fetchData(entry,signal,ready)}).then(()=>tx.commit(page=>{
      try {
        const payload=page.data;
        commit(payload,direction!==0);
        settle(payload);
      }finally{page.release();}
    })).catch(error=>{
      if(!active()||error?.code==='FEATURE_CANCELLED')return;
      slot.removeAttribute('aria-busy');
      slot.replaceChildren(el('div','sheet-notice',issue(error),act('重试',()=>state.refresh()),
        act('完整编辑器',()=>state.trusted())));
    });
    return state;
  }
  return {
    show,leave(){current?.dispose();return sdk.pages.leave();},
    dispose(){current?.dispose();drafts.clear();stage.cancel();}
  };
};
