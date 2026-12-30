/// Injected before theme scripts so page authors can await whale.ready().
const themeSdkScript = r'''
(() => {
  if (window.whale) return;
  let initialized;
  const ready = new Promise(resolve => { initialized = resolve; });
  const initialize = () => {
    if (window.flutter_inappwebview?.callHandler) initialized();
  };
  window.addEventListener('flutterInAppWebViewPlatformReady', initialize);
  initialize();
  const listeners = new Map([
    ['runtime.changed', new Set()],
    ['settings.changed', new Set()],
    ['navigation.changed', new Set()],
    ['plugins.changed', new Set()],
    ['storage.changed', new Set()]
  ]);
  const requestPrefix = `${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 12)}`;
  let requestSequence = 0;
  for (const name of listeners.keys()) {
    window.addEventListener(`whale:${name}`, event => {
      const value = Object.freeze({...event.detail});
      for (const listener of [...listeners.get(name)]) {
        try { listener(value); }
        catch (_) { /* One theme callback must not break other subscribers. */ }
      }
    });
  }
  function on(name, listener) {
    if (!listeners.has(name) || typeof listener !== 'function') {
      throw Object.assign(new Error('INVALID_EVENT'), {code: 'INVALID_EVENT'});
    }
    listeners.get(name).add(listener);
    return () => listeners.get(name).delete(listener);
  }
  async function call(method, params = {}, timeoutMs = 5000) {
    const id = `${requestPrefix}-${++requestSequence}`;
    let timer;
    let expired = false;
    const timeout = new Promise((_, reject) => {
      timer = setTimeout(() => {
        expired = true;
        reject(Object.assign(new Error('THEME_TIMEOUT'), {code: 'THEME_TIMEOUT'}));
      }, timeoutMs);
    });
    try {
      return await Promise.race([timeout, (async () => {
        await ready;
        if (expired) return;
        const response = await window.flutter_inappwebview.callHandler(
          'whaleTheme', {id, method, params});
        if (response?.id !== id) throw Object.assign(
          new Error('INVALID_RESPONSE_ID'), {code: 'INVALID_RESPONSE_ID'});
        if (!response?.ok) throw Object.assign(
          new Error(response?.error?.code || 'HOST_ERROR'), response?.error);
        return response.result;
      })()]);
    } finally { clearTimeout(timer); }
  }
  // <feature-sdk>
  // One live editor per surface. The host owns focus, validation and saves.
  const slots = {panel:null, toolbar:null};
  let queue = Promise.resolve();
  const serialize = task => {
    const reply = queue.then(task);
    queue = reply.catch(() => {});
    return reply;
  };
  const invalid = code => Object.assign(new Error(code), {code});
  // A bounded paint opportunity, never a per-frame round trip to the host.
  function paintTurn() {
    if (typeof requestAnimationFrame!=='function' || document.hidden) return Promise.resolve();
    return new Promise(resolve=>{
      let frame, timer;
      const done=()=>{ clearTimeout(timer); cancelAnimationFrame(frame); resolve(); };
      timer=setTimeout(done,160);
      frame=requestAnimationFrame(()=>{frame=requestAnimationFrame(done);});
    });
  }
  async function preparePanel(element,id,options={}) {
    const panel=await mount(element,id,{...options, staged:true});
    let finished=false;
    return Object.freeze({
      async commit(ready) {
        if(finished)throw invalid('FEATURE_INACTIVE');
        await paintTurn();
        if(finished)throw invalid('FEATURE_INACTIVE');
        finished=true;
        try {
          if (ready && ready()!==true) throw invalid('FEATURE_CANCELLED');
          await panel.update({staged:false});
          return panel;
        } catch(error){await panel.dispose();throw error;}
      },
      async cancel(){if(!finished){finished=true;await panel.dispose();}}
    });
  }
  // 只复用不可变的功能目录。业务值、草稿与命令可用状态都不能跨主题缓存。
  let directory;
  const catalog = () => directory ??= call('features.list').then(entries =>
    Object.freeze(entries.map(item=>Object.freeze({...item,
      actions:Object.freeze([...item.actions])})))
  ).catch(error=>{directory=undefined;throw error;});
  async function preparePage(id, options={}) {
    if(typeof id!=='string' || !id || (options.load && typeof options.load!=='function'))
      throw invalid('INVALID_PARAMS');
    const entry=(await catalog()).find(item=>item.id===id);
    if(!entry)throw invalid('INVALID_PARAMS');
    if(options.signal?.aborted)throw invalid('FEATURE_CANCELLED');
    let data=await options.load?.(entry,options.signal), released=false;
    if(options.signal?.aborted)throw invalid('FEATURE_CANCELLED');
    function check() {
      if(released)throw invalid('FEATURE_INACTIVE');
      if(options.signal?.aborted)throw invalid('FEATURE_CANCELLED');
    }
    return Object.freeze({
      entry,
      get data(){check();return data;},
      activate(draw) {
        check();
        if(typeof draw!=='function')throw invalid('INVALID_PARAMS');
        return draw(entry,data);
      },
      release(){released=true;data=undefined;}
    });
  }
  // 同一个表面只有一个活动业务分区。查询只返回可展示的数据，
  // 编辑器打开期间不允许自绘请求改写它的分区或覆盖尚未保存的草稿。
  let documentId;
  const pages=Object.freeze({
    prepare:preparePage,
    fields:id=>measuredCall('features.fields',{id},20000),
    update:(id,patch)=>measuredCall('features.update',{id,patch},120000),
    describe:(id,{signal}={})=>serialize(async()=>{
      if(signal?.aborted)throw invalid('FEATURE_CANCELLED');
      if(slots.panel||popup)throw invalid('FEATURE_BUSY');
      const model=await measuredCall('features.describe',{id},20000);
      documentId=id;
      if(signal?.aborted)throw invalid('FEATURE_CANCELLED');
      return model;
    }),
    execute:(id,action,target)=>serialize(()=>{
      if(slots.panel||popup||id!==documentId)throw invalid('FEATURE_INACTIVE');
      return measuredCall('features.execute',{id,action,...(target===undefined?{}:{target})},120000);
    }),
    leave:()=>serialize(async()=>{
      if(!documentId)return;
      if(slots.panel||popup)throw invalid('FEATURE_BUSY');
      await measuredCall('features.dismiss',{},60000);
      documentId=undefined;
    })
  });
  // 同一舞台只提交最后一次选择。不同布局可各自创建舞台，复用同一份功能目录。
  function createStage() {
    let pending;
    function begin() {
      pending?.cancel();
      let page, started=false;
      const check=()=>{if(pending!==transaction)throw invalid('FEATURE_CANCELLED');};
      const transaction=Object.freeze({
        async prepare(id,options) {
          check();
          if(started)throw invalid('FEATURE_BUSY');
          started=true;
          const ready=await preparePage(id,options);
          if(pending!==transaction){ready.release();check();}
          page=ready;
          return ready;
        },
        commit(draw) {
          check();
          if(!page || typeof draw!=='function')throw invalid('INVALID_PARAMS');
          pending=undefined;
          return page.activate(()=>draw(page));
        },
        cancel(){
          if(pending===transaction){pending=undefined;page?.release();}
        }
      });
      pending=transaction;
      return transaction;
    }
    return Object.freeze({begin,cancel:()=>pending?.cancel()});
  }
  const render=Object.freeze({...createStage(),createStage});
  function percentile(values,fraction) {
    return values[Math.ceil(values.length*fraction)-1]||0;
  }
  let sampling;
  const clock=()=>typeof performance==='undefined'?Date.now():performance.now();
  async function measuredCall(method,params,timeout) {
    const record=sampling;
    if(!record)return call(method,params,timeout);
    const start=clock();
    try { return await call(method,params,timeout); }
    finally {
      if(record===sampling && record.bridge.length<1024){
        const elapsed=clock()-start;
        record.bridge.push(elapsed);
        if(method==='features.present')record.mount.push(elapsed);
      }
    }
  }
  async function profile(ms=1200) {
    if(!Number.isInteger(ms)||ms<250||ms>3000)throw invalid('INVALID_PARAMS');
    if(sampling)throw invalid('FEATURE_BUSY');
    let frame,last;
    const intervals=[], input=[], bridge=[], mount=[];
    const measureInput=event=>{
      if(event.isTrusted && input.length<1024){
        const delay=clock()-event.timeStamp;
        if(delay>=0 && delay<60000)input.push(delay);
      }
    };
    const tick=t=>{
      if(last!=null && intervals.length<2048)intervals.push(t-last);
      last=t;frame=requestAnimationFrame(tick);
    };
    sampling={bridge,mount};
    try {
      window.addEventListener('pointerdown',measureInput,true);
      window.addEventListener('keydown',measureInput,true);
      frame=requestAnimationFrame(tick);
      const host=await call('features.profile',{ms});
      for(const values of [intervals,bridge,mount,input])values.sort((a,b)=>a-b);
      return {...host,webIntervals:intervals.length,webP95Ms:percentile(intervals,.95),
        webP99Ms:percentile(intervals,.99),webMaxMs:percentile(intervals,1),
        webOverBudget:intervals.filter(t=>t>1000/30+.1).length,
        bridgeCalls:bridge.length,bridgeP95Ms:percentile(bridge,.95),
        mounts:mount.length,mountP95Ms:percentile(mount,.95),
        inputs:input.length,inputP95Ms:percentile(input,.95)};
    } finally {
      sampling=undefined;
      cancelAnimationFrame(frame);
      window.removeEventListener('pointerdown',measureInput,true);
      window.removeEventListener('keydown',measureInput,true);
    }
  }
  function measure(slot, closingDialog) {
    const {element, id, style} = slot;
    const box = element.getBoundingClientRect();
    const w = Math.max(1, innerWidth), h = Math.max(1, innerHeight);
    const clip = (x, max) => Math.min(max, Math.max(0, x)) / max;
    const x = clip(box.left, w), y = clip(box.top, h);
    const width = clip(box.right, w) - x, height = clip(box.bottom, h) - y;
    const overlay = document.querySelector('dialog[open]');
    const visible = style.visible !== false && element.isConnected &&
      !document.hidden && !element.closest('[hidden], [inert]') &&
      (!overlay || overlay === closingDialog || overlay.contains(element)) &&
      getComputedStyle(element).visibility === 'visible' &&
      width > 0 && height > 0;
    const area = visible ? {x, y, width, height} :
      {x:0, y:0, width:1, height:1};
    return {id, ...area, visible, dark: !!style.dark,
      still: !!style.still || !!window.matchMedia?.('(prefers-reduced-motion: reduce)').matches,
      ...(slot.type==='panel' && style.motion ? {motion:style.motion} : {}),
      ...(slot.type==='panel' && style.staged ? {staged:true} : {}),
      ...(slot.type==='panel' && style.frozen ? {frozen:true} : {}),
      ...(slot.type==='panel' && style.flat ? {flat:true} : {}),
      ...(slot.type==='panel' && style.headerActions?.length ? {headerActions:style.headerActions} : {}),
      ...(slot.type==='panel' && style.field ? {field:style.field} : {}),
      ...(style.accent ? {accent:style.accent} : {})};
  }
  async function sync(slot, closingDialog) {
    const params = measure(slot, closingDialog);
    const key = JSON.stringify(params);
    if (key === slot.last) return;
    await measuredCall(slot.type === 'toolbar' ? 'features.toolbar' : 'features.present', params, 60000);
    if (slot.type==='panel') documentId=undefined;
    slot.last = key;
  }
  function observe(slot) {
    let frame;
    function change() {
      if (frame || slots[slot.type] !== slot) return;
      frame = requestAnimationFrame(() => {
        frame = 0;
        serialize(async () => {
          if (slots[slot.type] !== slot) return;
          if (!slot.element.isConnected) {
            await release(slot);
          } else await sync(slot);
        }).catch(error => slot.element.dispatchEvent(
          new CustomEvent('whale:featureerror', {detail:{code:error.code}})));
      });
    }
    const resize = new ResizeObserver(change);
    resize.observe(slot.element);
    const mutations = new MutationObserver(change);
    mutations.observe(document.documentElement, {childList:true, subtree:true,
      attributes:true, attributeFilter:['hidden','inert','open','class','style']});
    const events = ['resize','scroll','visibilitychange','transitionend','animationend'];
    for (const name of events) window.addEventListener(name, change, true);
    slot.stop = () => {
      resize.disconnect();
      mutations.disconnect();
      cancelAnimationFrame(frame);
      for (const name of events) window.removeEventListener(name, change, true);
    };
    change();
  }
  async function release(slot) {
    if (!slot || slots[slot.type] !== slot) return;
    await measuredCall(slot.type === 'toolbar' ? 'features.resetToolbar' : 'features.dismiss', {}, 60000);
    if (slot.type === 'panel' && commandMenu?.open) commandMenu.close();
    slot.stop();
    slots[slot.type] = null;
  }
  function mount(element, id, options = {}, type='panel') {
    return serialize(async () => {
      if (typeof element === 'string') element = document.querySelector(element);
      if (!(element instanceof HTMLElement) || !element.isConnected ||
          typeof id !== 'string') throw invalid('INVALID_PARAMS');
      if (popup && type === 'panel' && !popup.contains(element)) throw invalid('FEATURE_BUSY');
      const slot = {element, id, type, style:{...options}};
      await sync(slot);
      if (type === 'panel' && commandMenu?.open) commandMenu.close();
      slots[type]?.stop();
      slots[type] = slot;
      observe(slot);
      const update = (style = {}) => serialize(async () => {
          if (slots[type] !== slot) throw invalid('FEATURE_INACTIVE');
          const old = slot.style;
          slot.style = {...old, ...style};
          try { await sync(slot); } catch (error) { slot.style = old; throw error; }
        });
      return Object.freeze({
        id, update,
        freeze: () => update({frozen:true}),
        resume: () => update({frozen:false}),
        menu: () => showCommands(slot),
        actions: () => slots.panel === slot ? measuredCall('features.actions', {id}) :
          Promise.reject(invalid('FEATURE_INACTIVE')),
        invoke: action => slots.panel === slot ? measuredCall('features.invoke', {id, action}, 120000) :
          Promise.reject(invalid('FEATURE_INACTIVE')),
        dispose: () => serialize(() => release(slot))
      });
    });
  }
  // A standalone editor uses the same measured slot as a custom layout. It
  // hands the original handle back to its owner after the user finishes.
  let popup = null;
  async function openFeature(id, options = {}) {
    if (popup || document.querySelector('dialog[open]')) throw invalid('FEATURE_BUSY');
    const dialog = document.createElement('dialog');
    popup = dialog;
    const previousFocus = document.activeElement;
    let previous, handle, closing, resolveClosed;
    const closed = new Promise(done => {resolveClosed = done;});
    const dismiss = document.createElement('button');
    const title = document.createElement('strong');
    const header = document.createElement('div');
    const body = document.createElement('div');
    dialog.setAttribute('data-whale-feature', 'editor');
    const dark = options.dark ?? slots.panel?.style.dark ??
      !!window.matchMedia?.('(prefers-color-scheme: dark)').matches;
    const style = {...slots.panel?.style, field:undefined, headerActions:undefined, ...options, dark, visible:true};
    Object.assign(dialog.style, {display:'flex', flexDirection:'column', margin:'auto',
      boxSizing:'border-box', width:'min(96vw, 1160px)', height:'min(92vh, 960px)',
      maxWidth:'98vw', maxHeight:'96vh', padding:'14px', border:'1px solid #8e98ad66',
      borderRadius:'22px', color:dark?'#f5f7ff':'#172238', background:dark?'#171d2a':'#f5f7fc',
      boxShadow:'0 20px 100px #06142a44', overflow:'hidden', font:'15px system-ui, sans-serif'});
    Object.assign(header.style, {display:'flex', alignItems:'center', justifyContent:'space-between',
      gap:'16px', padding:'0 4px 10px 10px', flex:'none'});
    Object.assign(body.style, {flex:'1', minHeight:'0', position:'relative'});
    Object.assign(dismiss.style, {background:'#8494af29', color:'inherit', padding:'8px 18px',
      font:'inherit', cursor:'pointer', border:'none', borderRadius:'20px'});
    dismiss.type = 'button';
    dismiss.textContent = '完成';
    header.append(title,dismiss);
    dialog.append(header,body);
    try {
      const entry = (await catalog()).find(item => item.id === id);
      if (!entry) throw invalid('INVALID_PARAMS');
      if (document.querySelector('dialog[open]')) throw invalid('FEATURE_BUSY');
      previous = slots.panel;
      title.textContent = entry.label;
      dialog.setAttribute('aria-label',entry.label);
      document.body.append(dialog);
      dialog.showModal();
      handle = await mount(body,id,style);

    } catch (error) {
      dialog.remove();
      popup = null;
      throw error;
    }
    const finish = () => {
      popup = null;
      if (dialog.open) dialog.close();
      dialog.remove();
      if (previousFocus?.isConnected) previousFocus.focus({preventScroll:true});
      resolveClosed();
    };
    const close = () => {
      if (closing) return closing;
      closing = serialize(async () => {
        dismiss.disabled = true;
        try {
          const current = slots.panel;
          if (current?.element === body) {
            if (previous?.element.isConnected) {
              // Revealing the previous editor is one transaction. A save
              // failure keeps the user in the dialog so changes can be fixed.
              previous.last = null;
              await sync(previous, dialog);
              current.stop();
              slots.panel = previous;
              observe(previous);
            } else {
              await release(current);
            }
          }
          finish();
        } catch (error) {
          closing = null;
          dismiss.disabled = false;
          throw error;
        }
      });
      return closing;
    };
    const requestClose = event => {
      event.preventDefault();
      close().catch(error => {
        title.textContent = error.code === 'SAVE_PENDING' ? '修改尚未保存，请检查后重试' : '请完成当前操作后重试';
        dialog.dispatchEvent(new CustomEvent('whale:featureerror',{detail:{code:error.code}}));
      });
    };
    dismiss.addEventListener('click',requestClose);
    dialog.addEventListener('cancel',requestClose);
    dialog.addEventListener('close',requestClose);
    dialog.restorePanel = close;
    return Object.freeze({...handle, close, dispose: close, closed});
  }
  async function runFeature(id, action, options) {
    const opened = await openFeature(id, options);
    try {
      const result = await opened.invoke(action);
      return Object.freeze({...opened, result});
    } catch (error) {
      await opened.close();
      throw error;
    }
  }
  async function openField(path, options) {
    const field = (await measuredCall('settings.fields')).find(item => item.path === path);
    if (!field) throw invalid('INVALID_PARAMS');
    return openFeature(field.feature, {...options, field:path});
  }
  // The list contains trusted, localized labels and availability only. A
  // selection must still pass the host's active, visibility and consent checks.
  let commandMenu;
  async function showCommands(slot) {
    if (!slot || slot !== slots.panel) throw invalid('FEATURE_INACTIVE');
    if (commandMenu || document.querySelector('dialog[open]')) throw invalid('FEATURE_BUSY');
    const commands = await measuredCall('features.actions',{id:slot.id});
    if (slots.panel !== slot) throw invalid('FEATURE_INACTIVE');
    if (commandMenu || document.querySelector('dialog[open]')) throw invalid('FEATURE_BUSY');
    const prev = document.activeElement;
    const dialog = document.createElement('dialog');
    const title = document.createElement('strong');
    const cancel = document.createElement('button');
    const head = document.createElement('div');
    const list = document.createElement('div');
    dialog.setAttribute('data-whale-commands',slot.id);
    dialog.setAttribute('aria-label','当前功能区操作');
    const dark = slot.style.dark;
    Object.assign(dialog.style,{margin:'auto',padding:'22px',boxSizing:'border-box',
      width:'min(92vw, 520px)',maxHeight:'84vh',border:'1px solid #9ba5c444',
      borderRadius:'24px',font:'15px system-ui, sans-serif',overflow:'auto',
      color:dark?'#f3f6ff':'#132343',background:dark?'#171d2a':'#fafcff',
      boxShadow:'0 18px 64px #06142a42'});
    Object.assign(head.style,{display:'flex',gap:'12px',justifyContent:'space-between',
      marginBottom:'16px',alignItems:'center'});
    Object.assign(list.style,{display:'grid',gap:'8px',
      gridTemplateColumns:'repeat(auto-fit,minmax(min(100%,188px),1fr))'});
    const buttonStyle = {padding:'11px 14px',border:'none',font:'inherit',color:'inherit',
      borderRadius:'14px',textAlign:'start',background:'#758dc222',cursor:'pointer'};
    title.textContent = '当前功能区操作';
    cancel.type = 'button';
    cancel.textContent = '取消';
    Object.assign(cancel.style,buttonStyle,{padding:'7px 14px'});
    head.append(title,cancel);
    dialog.append(head,list);
    let selected;
    for (const item of commands) {
      const button = document.createElement('button');
      button.type = 'button';
      button.textContent = item.label;
      button.dataset.whaleCommand = item.action;
      button.disabled = !item.enabled;
      Object.assign(button.style,buttonStyle);
      if (!item.enabled) Object.assign(button.style,{opacity:'.52',cursor:'not-allowed'});
      button.addEventListener('click',() => {
        if (!item.enabled || !dialog.open) return;
        selected = item.action;
        dialog.close();
      });
      list.append(button);
    }
    if (!commands.length) list.textContent = '当前没有可用操作';
    cancel.addEventListener('click',() => dialog.close());
    commandMenu = dialog;
    try {
      document.body.append(dialog);
      const done = new Promise(resolve => dialog.addEventListener('close', resolve, {once:true}));
      dialog.showModal();
      await done;
    } finally {
      commandMenu = null;
      dialog.remove();
      if (prev?.isConnected) prev.focus({preventScroll:true});
    }
    if (!selected) return null;
    // The editor may have been hidden while the menu was displayed.
    await serialize(async () => {
      if (slots.panel !== slot) throw invalid('FEATURE_INACTIVE');
      await sync(slot);
    });
    await measuredCall('features.invoke',{id:slot.id,action:selected},120000);
    return selected;
  }
  // A directory is optional. The buttons it creates use the same public
  // attributes as hand-written navigation and take the theme's own styles.
  async function directoryFor(root, getId) {
    const list = root.querySelector('[data-whale-directory]');
    if (!list) return () => {};
    const input = root.querySelector('[data-whale-search]');
    const [features,fields] = await Promise.all([
      measuredCall('features.list'), input ? measuredCall('settings.fields') : []
    ]);
    const render = () => {
      const term = input?.value.trim().toLowerCase() || '';
      const buttons = [];
      for (const f of features) {
        if (![f.label,f.id,f.keywords].join(' ').toLowerCase().includes(term)) continue;
        const button = document.createElement('button');
        button.type = 'button';
        button.textContent = f.label;
        button.dataset.whaleShow = f.id;
        button.setAttribute('aria-pressed',String(getId() === f.id));
        buttons.push(button);
      }
      if (term) for (const f of fields) {
        if (!(f.label+' '+f.path).toLowerCase().includes(term)) continue;
        const button = document.createElement('button');
        button.type = 'button';
        button.textContent = f.label;
        button.dataset.whaleField = f.path;
        buttons.push(button);
      }
      list.replaceChildren(...buttons);
      if (!buttons.length) list.textContent = '没有匹配项';
    };
    const focus = () => {
      if (input && !document.querySelector('dialog[open]')) input.focus();
    };
    const keyboard = event => {
      if (input && (event.ctrlKey || event.metaKey) && event.key.toLowerCase() === 'k' &&
          !document.querySelector('dialog[open]')) {
        event.preventDefault();
        focus();
      } else if (event.key === 'Enter' && event.target === input && !event.isComposing) {
        event.preventDefault();
        list.querySelector('button')?.click();
      }
    };
    render();
    input?.addEventListener('input',render);
    root.addEventListener('keydown',keyboard);
    window.addEventListener('whale:features.search',focus);
    return () => {
      input?.removeEventListener('input',render);
      root.removeEventListener('keydown',keyboard);
      window.removeEventListener('whale:features.search',focus);
      list.replaceChildren();
    };
  }
  // Optional delegation lets a theme use plain HTML buttons with no router.
  async function bindFeatures(root = document, options = {}) {
    const region = root.querySelector('[data-whale-slot]');
    const bar = root.querySelector('[data-whale-toolbar]');
    let panel, toolbar, active = true, removeDirectory;
    const report = (target, error) => {
      target.dispatchEvent(new CustomEvent('whale:featureerror', {
        bubbles:true, detail:{code:error.code || 'HOST_ERROR'}
      }));
    };
    const show = async (id, style = {}) => {
      if (!active || !region) throw invalid('FEATURE_INACTIVE');
      panel = await mount(region, id, {...options, ...style});
      if (!active) { await panel.dispose(); throw invalid('FEATURE_INACTIVE'); }
      for (const tab of root.querySelectorAll('[data-whale-show]')) {
        tab.setAttribute('aria-pressed', String(tab.dataset.whaleShow === id));
      }
      region.dispatchEvent(new CustomEvent('whale:presented', {bubbles:true,detail:{id}}));
      return panel;
    };
    const click = async event => {
      const button = event.target.closest?.(
        '[data-whale-show],[data-whale-open],[data-whale-field],[data-whale-run],[data-whale-invoke],[data-whale-menu]');
      if (!button || !root.contains(button) || button.matches(':disabled,[aria-disabled=true]')) return;
      event.preventDefault();
      const d = button.dataset;
      try {
        if (d.whaleShow) await show(d.whaleShow);
        else if (d.whaleField) await openField(d.whaleField,options);
        else if (d.whaleOpen) await openFeature(d.whaleOpen,options);
        else if (d.whaleMenu !== undefined) {
          if (!panel) throw invalid('FEATURE_INACTIVE');
          await panel.menu();
        } else if (d.whaleRun) {
          const [id,command] = d.whaleRun.split('#');
          if (!id || !command) throw invalid('INVALID_PARAMS');
          await runFeature(id,command,options);
        } else if (d.whaleInvoke) {
          if (!panel) throw invalid('FEATURE_INACTIVE');
          await panel.invoke(d.whaleInvoke);
        }
      } catch (error) { report(button,error); }
    };
    const dispose = async () => {
      if (panel) await panel.dispose();
      if (toolbar) await toolbar.dispose();
      removeDirectory?.();
      root.removeEventListener('click', click);
      active = false;
    };
    try {
      removeDirectory = await directoryFor(root, () => panel?.id);
      if (bar) toolbar = await mount(bar,'system.toolbar',options,'toolbar');
      if (region?.dataset.whaleSlot) await show(region.dataset.whaleSlot);
      root.addEventListener('click', click);
      return Object.freeze({
        show,
        get panel() { return panel; },
        get toolbar() { return toolbar; },
        dispose
      });
    } catch (error) {
      await dispose();
      throw error;
    }
  }
  // Single local clock. Drop late samples instead of replaying a backlog.
  function animate(draw,{ms=300,fps=480,still=false}={}) {
    if(typeof draw!=='function'||!Number.isInteger(fps)||fps<30||fps>480||
       !Number.isFinite(ms)||ms<0)throw invalid('INVALID_PARAMS');
    let frame, first, previous=-1, stopped=false;
    const cancel=()=>{stopped=true;cancelAnimationFrame(frame);};
    if(!ms || still || window.matchMedia?.('(prefers-reduced-motion: reduce)').matches){
      draw(1);return ()=>{};
    }
    function tick(now){
      if(stopped)return;
      first??=now;
      const elapsed=Math.max(0,now-first), index=Math.floor(elapsed*fps/1000+1e-5);
      if(elapsed>=ms){draw(1);return;}
      if(index!==previous){previous=index;draw(elapsed/ms);}
      if(!stopped)frame=requestAnimationFrame(tick);
    }
    frame=requestAnimationFrame(tick);
    return cancel;
  }
  const featureApi = Object.freeze({
    animate, pages, render,
    prepare: preparePanel, profile,
    bind: bindFeatures,
    open: openFeature, run: runFeature,
    menu: () => showCommands(slots.panel),
    list: () => catalog().then(items=>items.map(item=>({...item,actions:[...item.actions]}))),
    actions: (id = slots.panel?.id) => id ? measuredCall('features.actions', {id}) :
      Promise.reject(invalid('FEATURE_INACTIVE')),
    mount: (element, id, options) => mount(element, id, options),
    toolbar: (element, options) => mount(element, 'system.toolbar', options, 'toolbar'),
    unmount: () => popup?.restorePanel ? popup.restorePanel() : serialize(() => release(slots.panel)),
    invoke: (id, action) => measuredCall('features.invoke', {id, action}, 120000)
  });
  // </feature-sdk>
  Object.defineProperty(window, 'whale', {value: Object.freeze({
    features: featureApi, pages, render,
    performance: Object.freeze({getMetrics:profile}),
    ready: () => measuredCall('app.getInfo'),
    theme: Object.freeze({
      ready: (options={}) => measuredCall('theme.ready',options),
      presented: async () => { await paintTurn(); return measuredCall('theme.presented'); }
    }),
    assets: Object.freeze({
      readText: path => measuredCall('assets.readText', {path}),
      readJson: async path => JSON.parse(await measuredCall('assets.readText', {path}))
    }),
    app: Object.freeze({getInfo: () => measuredCall('app.getInfo')}),
    runtime: Object.freeze({getStatus: () => measuredCall('runtime.getStatus'),
      start: () => measuredCall('runtime.start', {}, 60000), stop: () => measuredCall('runtime.stop', {}, 60000),
      restart: () => measuredCall('runtime.restart', {}, 60000)}),
    storage: Object.freeze({get: key => measuredCall('storage.get', {key}),
      set: (key, value) => measuredCall('storage.set', {key, value}),
      remove: key => measuredCall('storage.remove', {key}), clear: () => measuredCall('storage.clear')}),
    settings: Object.freeze({get: () => measuredCall('settings.get'),
      fields: () => measuredCall('settings.fields'),
      describe: async id => (await measuredCall('settings.fields')).filter(field=>field.feature===id),
      openField,
      readFields: paths => measuredCall('settings.readFields', {paths}, 20000),
      updateFields: patch => measuredCall('settings.updateFields', {patch}, 120000),
      update: patch => measuredCall('settings.update', {patch}, 60000)}),
    persona: Object.freeze({presets: Object.freeze({list: () => measuredCall('persona.presets.list'), create: (name, expectedSourcePreset) => measuredCall('persona.presets.create', {name, expectedSourcePreset}, 60000), rename: (id, name) => measuredCall('persona.presets.rename', {id, name}, 60000), delete: id => measuredCall('persona.presets.delete', {id}, 60000)}), get: () => measuredCall('persona.get'),
      update: (patch, expectedSourcePreset) => measuredCall('persona.update', {patch, expectedSourcePreset}, 60000),
      list: () => measuredCall('persona.list'),
      select: id => measuredCall('persona.select', {id}, 60000)}),
    reminders: Object.freeze({getSettings: () => measuredCall('reminders.getSettings'),
      updateSettings: patch => measuredCall('reminders.updateSettings', {patch}, 60000),
      list: ({limit} = {}) => measuredCall('reminders.list',
      limit === undefined ? {} : {limit}),
      create: reminder => measuredCall('reminders.create', reminder, 60000),
      cancel: id => measuredCall('reminders.cancel', {id}, 60000)}),
    voice: Object.freeze({providers: () => measuredCall('voice.providers', {}, 60000), models: provider => measuredCall('voice.models', {provider}, 60000), voices: (provider, model) => measuredCall('voice.voices', {provider, model}, 60000), getStatus: () => measuredCall('voice.getStatus'), getSettings: () => measuredCall('voice.getSettings'), update: patch => measuredCall('voice.update', {patch}, 60000)}),
    moments: Object.freeze({list: (options = {}) => measuredCall('moments.list', options), getSettings: () => measuredCall('moments.getSettings'), update: patch => measuredCall('moments.update', {patch}, 60000)}),
    bridge: Object.freeze({restart: () => measuredCall('bridge.restart', {}, 60000), getStatus: () => measuredCall('bridge.getStatus')}),
    stickers: Object.freeze({getStatus: () => measuredCall('stickers.getStatus'),
      list: (options = {}) => measuredCall('stickers.list', options),
      thumbnails: ids=>measuredCall('stickers.thumbnails',{ids},45000),
      rescan: () => measuredCall('stickers.rescan', {}, 60000)}),
    diagnostics: Object.freeze({summary: () => measuredCall('diagnostics.summary')}),
    plugins: Object.freeze({list: (options = {}) => measuredCall('plugins.list', options)}),
    window: Object.freeze({minimize: () => measuredCall('window.minimize'),
      maximize: () => measuredCall('window.maximize'), restore: () => measuredCall('window.restore')}),
    capabilities: Object.freeze({get: () => measuredCall('capabilities.get')}),
    events: Object.freeze({on, off: (name, listener) => {
      if (listeners.has(name)) listeners.get(name).delete(listener);
    }}),
    navigation: Object.freeze({getCurrent: () => measuredCall('navigation.getCurrent'),
      navigate: page => measuredCall('navigation.navigate', {page}),
      openNative: page => measuredCall('navigation.openNative', {page})})
  }), writable: false, configurable: false});
})();
''';
