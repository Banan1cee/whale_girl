'use strict';
// Whalehaus 使用网页表单。SDK 只提供业务投影和原生业务操作，不决定页面布局。
window.createWhaleWorkspace = function createWhaleWorkspace(ui) {
  const {sdk,el,button,icon,toast,controls,fields,style,issue,app,play,smooth} = ui;
  const stage = sdk.render.createStage();
  const drafts = new Map();
  const muted = value => el('p','sheet-note',value);
  const titles = {
    'persona.profile':'基本资料', 'persona.appearance':'形象与故事', 'persona.expression':'回复习惯',
    'persona.memory':'对话上下文','voice.delivery':'语音发送','moments.publish':'发表计划',
    'themes.builtin':'原生主题设置','reminders.rules':'提醒频率','bridge.compatibility':'接收与回应',
    'bridge.delivery':'后台输入','moments.proactive':'主动评论','moments.cache':'自动读取',
    'stickers.rules':'选图和发送','reminders.diary':'每日记录','reminders.care':'主动关心','reminders.group':'群聊冷场'
  };
  const descriptions = {
    'persona.owners':'主人身份只在鲸鲸的账号选择器中显示。可以添加多位主人，或修改已绑定的账号。',
    'persona.knowledge':'全局知识适用于所有人。个人和群聊知识只在对应会话生效。',
    'moments.assistant':'查看待处理的评论，核对回复后再发送。联系人与回复内容由鲸鲸保护。',
    'moments.interact':'从最近的动态中选择一条，在鲸鲸中确认互动对象与内容。',
    'bridge.scope':'按联系人和群聊选择允许鲸鲸回复的范围。',
    'bridge.console':'控制台日志仅在鲸鲸窗口内查看，主题不会获取聊天内容。',
    'diagnostics.logs':'在鲸鲸中查看运行日志、筛选错误或导出诊断信息。',
    'diagnostics.maintenance':'在更改本机配置之前，可以先保存一份备份。',
    'settings.admin':'请在鲸鲸的安全输入框中设置管理员口令。主题不会读取口令。',
    'settings.system':'查看当前版本、检查更新或打开使用教程。',
    'plugins.themes':'在这里下载、更新或卸载文件。启用主题和启动动画请前往「外观与主题」。',
    'themes.installed':'完整主题立即生效。启动动画从下次打开鲸鲸时生效。',
    'voice.devices':'在设备选择器中检查输出设备、测试语音和管理驱动。',
    'stickers.packs':'查看已安装的表情包，或从市场导入新内容。'
  };
  const supplemental = new Set(['reminders.diary','reminders.care','reminders.group',
    'stickers.rules','moments.proactive','moments.cache','bridge.compatibility','bridge.delivery']);
  const field = (path,label,kind,more={}) => ({path,label,kind,...more});
  const numeric = (path,label,min,max,unit='',step=1)=>field(path,label,'num',{min,max,unit,step});
  const toggle=(path,label)=>field(path,label,'bool');
  const prose=(path,label,maxLength,rows=4)=>field(path,label,'textarea',{maxLength,rows});
  const layouts={
    'persona.profile':[field('name','名字','text',{maxLength:80}),numeric('age','年龄',0,150,'岁'),
      field('job','职业','text',{maxLength:200,wide:true}),prose('personality','性格',4000,6)],
    'persona.appearance':[prose('appearance','外观',4000),prose('background','经历',12000,7)],
    'persona.expression':[numeric('privateMaxChars','私聊字数上限',40,4000,'字'),numeric('groupMaxChars','群聊字数上限',20,4000,'字'),
      numeric('maxBubbles','最多拆分',1,8,'条'),numeric('emojiChance','颜文字概率',0,1,'',.01),
      prose('customPrompt','自定义补充',24000,6)],
    'persona.memory':[numeric('historyTurns','私聊历史',4,400,'条'),numeric('groupHistoryTurns','群聊历史',2,300,'条')],
    'voice.delivery':[toggle('enabled','启用语音'),toggle('privateChats','私聊'),toggle('groups','群聊'),
      numeric('probability','自动发送概率',0,100,'%',.1),numeric('timeout','合成超时',5,90,'秒',.1)],
    'reminders.rules':[toggle('enabled','开启提醒'),numeric('maxPerDay','每天上限',0,200,'次'),
      numeric('quietAfterMinutes','刚聊过时跳过',0,1440,'分钟')],
    'moments.publish':[toggle('featureEnabled','允许发表'),toggle('enabled','定时发表'),toggle('withImage','按情绪配图'),
      numeric('interval','发表间隔',.5,168,'小时',.1),numeric('maxPerDay','每日上限',0,100,'条')],
    'themes.builtin':[field('theme','颜色模式','select',{options:[{value:'light',label:'浅色'},{value:'dark',label:'深色'}]}),
      toggle('monet','壁纸取色'),toggle('textHalo','文字描边'),
      numeric('backdropOpacity','背景不透明度',0,1,'',.01),numeric('surfaceOpacity','面板不透明度',0,1,'',.01)]
  };
  const overview={
    'persona.presets':[['presets','预设']], 'persona.owners':[['owners','主人账号']],
    'persona.knowledge':[['knowledge','知识条目']], 'persona.memory':[['conversations','会话']],
    'voice.devices':[['devices','可选设备'],['testing','设备测试'],['hasDeviceError','设备异常']],
    'voice.model':[['providers','服务商']], 'moments.assistant':[['pending','待处理'],['contacts','白名单']],
    'moments.interact':[['posts','缓存动态']], 'bridge.accounts':[['accounts','发现的账号'],['switching','正在切换']],
    'bridge.scope':[['whitelistOnly','仅限白名单']], 'bridge.console':[['logs','日志条目'],['paused','暂停滚动']],
    'diagnostics.logs':[['logs','日志条目'],['onlyErrors','仅看错误']],
    'stickers.packs':[['installed','已安装'],['online','内核在线'],['pending','待处理']],
    'plugins.overview':[['enabled','插件服务'],['offline','离线目录']]
  };
  const mainActions={
    'persona.owners':['addOwner','editOwner','removeOwner'],'persona.knowledge':['import','saveKnowledge','editKnowledge','deleteKnowledge'],
    'persona.presets':['editTitle','create','export','exportPrompt'],'persona.memory':['memoryChats','clearMemory'],
    'voice.devices':['test','cancelTest','driver'],'voice.model':['models','voices','checkKey','preview'],
    'moments.assistant':['loadComments','pickContacts','reviewReply','check'],'moments.proactive':['targets','preview'],
    'moments.publish':['publish','imagesHappy','imagesCute','imagesAngry'],'moments.cache':['read'],'moments.interact':['interact','copy'],
    'stickers.gallery':['add','recent','createCategory','match'],'stickers.packs':['importLocal','previewPack','togglePack','uninstallPack'],
    'stickers.rules':['pickDirectory','testSend'],'reminders.diary':['generate','folder'],'reminders.group':['pickGroups'],
    'bridge.accounts':['bind','switchAccount','restart'],'bridge.compatibility':['bind','data'],'bridge.scope':['contacts'],
    'bridge.console':['pause','copy','logFile','clear'],'diagnostics.checks':['uia','loopback'],
    'diagnostics.logs':['export','copy','clear'],'diagnostics.environment':['data'],'diagnostics.maintenance':['backup','restore','reset'],
    'status.host':['refreshHost','guide','displayOff'],'settings.system':['update','notices','tutorial','sponsor'],
    'settings.admin':['clearAdmin'],'settings.advanced.runtime':['importMemory'],'themes.builtin':['backdrop','clearBackdrop','restore']
  };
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
    for(const [key,title] of specs || []){
      const value=values?.[key];
      if(value==null || value==='')continue;
      const name=typeof value==='boolean'?(value?'是':'否'):String(value);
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
    const undo=act('撤销修改',()=>{drafts.delete(key);state.refresh();});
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
    state.reset=()=>undo.click();
    section(root,titles[id]||'参数设置',form);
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
    if(supplemental.has(id))get('extra',async()=>{await ready;return sdk.pages.fields(id);});
    if(page==='settings'){
      const schema=fields.filter(f=>f.feature===id);
      data.direct=schema.filter(f=>f.direct);
      data.secure=schema.filter(f=>!f.direct);
      if(data.direct.length)get('settings',()=>sdk.settings.readFields(data.direct.map(f=>f.path)));
    }
    if(page==='persona' && (layouts[id]||id==='persona.presets'))get('persona',()=>sdk.persona.get());
    if(id==='persona.presets')get('presets',()=>sdk.persona.presets.list());
    if(page==='voice')get('voice',()=>sdk.voice.getSettings());
    if(id==='moments.publish')get('publish',()=>sdk.moments.getSettings());
    if(id==='moments.cache'||id==='moments.interact')get('feed',()=>sdk.moments.list({limit:50}));
    if(id==='reminders.rules')get('rules',()=>sdk.reminders.getSettings());
    if(id==='reminders.list')get('reminders',()=>sdk.reminders.list({limit:100}));
    if(id==='stickers.gallery'){
      get('gallery',()=>sdk.stickers.list({limit:100}));
      get('library',()=>sdk.stickers.getStatus());
    }
    if(id==='themes.builtin')get('appearance',()=>sdk.settings.get());
    if(page==='bridge')get('connection',()=>sdk.bridge.getStatus());
    if(page==='status'||page==='diagnostics')get('diagnostics',()=>sdk.diagnostics.summary());
    await Promise.all(jobs);
    return {data,failed};
  }

  function catalogue(state,root,model){
    const themes=state.id==='themes.installed';
    const records=listOf(model.items);
    const labels={true:'已安装',false:'可下载'};

    if(!themes && model.summary.accepted===false){
      section(root,'使用插件市场',muted('首次打开需要阅读并确认使用须知。'),act('阅读并确认',()=>state.trusted(),'major'));
      return;
    }
    const search=el('input','sheet-input package-search');
    search.type='search'; search.placeholder='按名称或作者搜索';
    search.setAttribute('aria-label',search.placeholder);
    const list=el('div','package-list');
    let filter='全部';
    function render(){
      const query=search.value.trim().toLowerCase();
      const matches=records.filter(p=>(filter==='全部'||labels[p.installed]===filter) &&
        [p.name,p.author,p.id].join(' ').toLowerCase().includes(query));
      list.replaceChildren();
      function row(p,index){
        const media=el('span','package-stamp',icon(themes?(p.startup?'play':'themes'):p.theme?'themes':'plugins'));
        const info=el('div','line-copy',el('strong','',p.name),
          el('small','',[p.builtIn?'内置':p.author,p.version?'v'+p.version:'',
            p.compatible===false?'版本不兼容':'',!themes&&p.installed?'已安装':''].filter(Boolean).join(' · ')));
        const line=el('article','package-line',media,info);
        if(themes){
          if(p.selected)line.append(el('span','sheet-badge',p.startup?'下次启动使用':'使用中'));
          else line.append(act(p.startup?'选择动画':'使用主题',()=>state.invoke(p.startup?'startup':'apply',p.id),'major'));
        } else {
          const persona=state.id==='plugins.personas', pack=state.id==='plugins.stickers';
          if(persona)line.append(act(p.installed?'管理人设':'安装人设',()=>state.invoke('managePersona',p.id)));
          else if(p.installed){
            if(!p.theme)line.append(act(p.enabled?'停用':'启用',()=>state.invoke('toggleItem',p.id)));
            line.append(act('卸载',()=>state.invoke('uninstall',p.id),'caution'));
          }else if(pack)line.append(act('查看详情',()=>state.invoke('details')));
          else if(p.compatible!==false)line.append(act('安装',()=>state.invoke('installFromMarket',p.id),'major'));
        }
        list.append(line);
      }
      if(themes){
        list.append(el('h3','sheet-title','完整主题'));
        const native=model.summary.native;
        list.append(el('article','package-line',el('span','package-stamp',icon('themes')),
          el('div','line-copy',el('strong','','原生外观'),el('small','','随启动器提供')),
          native?el('span','sheet-badge','使用中'):act('恢复原生外观',()=>state.invoke('restore'))));
        matches.filter(p=>!p.startup).forEach(row);
        list.append(el('h3','sheet-title','启动动画'));
        matches.filter(p=>p.startup).forEach(row);
        if(!matches.some(p=>p.startup&&!p.builtIn))list.append(muted('可在插件市场下载独立启动页。'));
      }else {
        matches.forEach(row);
        if(!matches.length)list.append(muted(query?'没有匹配的包。':filter==='已安装'?'还没有安装此类包。':'暂时没有可用的市场条目。'));
      }
    }
    if(!themes){
      const switcher=el('div','sheet-switcher');
      for(const label of ['全部','已安装','可下载']){
        const b=act(label,()=>{
          filter=label;
          for(const option of switcher.children)option.setAttribute('aria-pressed',String(option===b));
          render();
        });
        b.setAttribute('aria-pressed',String(label===filter));
        switcher.append(b);
      }
      search.addEventListener('input',render);
      root.append(el('div','sheet-utils',switcher,search));
    }
    render();
    root.append(list);
  }

  function gallery(state,root,data){
    const grid=el('div','tile-grid'), picker=el('select','sheet-input');
    const search=el('input','sheet-input');
    search.type='search';search.placeholder='按情绪、标签或文件名查找';
    search.setAttribute('aria-label',search.placeholder);
    picker.setAttribute('aria-label','图库分类');
    const options=[{label:'全部分类',id:'',count:data.library?.total},...listOf(data.library?.categories)];
    for(const c of options){
      const label=c.label+(Number.isFinite(c.count)?' · '+c.count:'');
      const o=el('option','',label);o.value=c.id;picker.append(o);
    }
    let items=data.gallery,seq=0,observer,reading=false,pending=new Map();
    const cache=new Map();
    const fill=async()=>{
      if(reading || !state.active())return;
      reading=true;
      try {
        while(pending.size && state.active()){
          const batch=Array.from(pending.entries()).slice(0,8);
          for(const [id] of batch)pending.delete(id);
          const previews=await sdk.stickers.thumbnails(batch.map(([id])=>id)).catch(()=>({}));
          if(!state.active())return;
          for(const [id,node] of batch){
            const url=previews[id];
            if(typeof url!=='string'||!url.startsWith('data:image/png;base64,'))continue;
            if(cache.size>=100)cache.delete(cache.keys().next().value);
            cache.set(id,url);
            if(node.isConnected){node.src=url;node.hidden=false;}
          }
        }
      }finally{reading=false;}
    };
    const render=()=>{
      observer?.disconnect();pending.clear();grid.replaceChildren();
      const term=search.value.trim().toLowerCase();
      if(ui.caps.stickersPreview && typeof IntersectionObserver!=='undefined'){
        observer=new IntersectionObserver(entries=>{
          for(const e of entries){
            const node=e.target,id=node.dataset.image;
            if(!e.isIntersecting)pending.delete(id);
            else {pending.set(id,node);observer.unobserve(node);}
          }
          fill();
        },{root:state.slot,rootMargin:'60px'});
      }
      for(const item of items){
        if(![item.label,item.id,...item.tags].join(' ').toLowerCase().includes(term))continue;
        const image=el('img','tile-image');
        image.alt='';image.dataset.image=item.id;
        const tile=act('',()=>state.invoke('editImage',item.id),'sticker-tile');
        tile.title='查看和编辑图片';
        tile.append(el('span','tile-art',icon('stickers'),image),el('strong','',item.label),
          el('small','',item.tags.join(' · ')||'尚无标签'));
        if(cache.has(item.id))image.src=cache.get(item.id);
        else observer?.observe(image);
        grid.append(tile);
      }
      if(!grid.childElementCount)grid.append(muted('没有匹配的表情包。'));
    };
    picker.addEventListener('change',async()=>{
      const request=++seq;
      try{
        const result=picker.value?await sdk.stickers.list({category:picker.value,limit:100}):data.gallery;
        if(!state.active()||request!==seq)return;
        items=result;render();
      }catch(e){if(state.active()&&request===seq)toast(issue(e));}
    });
    search.addEventListener('input',render);
    state.cleanup=()=>{observer?.disconnect();pending.clear();cache.clear();};
    root.append(el('div','sheet-utils',picker,search),grid);
    if(data.library?.total>100)root.append(muted('每个分类先列出 100 张，可在完整图库中查看全部。'));
    render();
  }

  function render(state,root,{data,failed}){
    const {entry,id}=state;
    const model=state.model=data.model||{actions:[],summary:{},items:[]};
    const body=el('div','sheet-body');
    if(descriptions[id])body.append(muted(descriptions[id]));
    indicators(body,model.summary,overview[id]);
    if(data.extra){
      const values=Object.fromEntries(data.extra.map(f=>[f.path,f.value]));
      editor(state,body,data.extra,values,patch=>sdk.pages.update(id,patch));
    }
    if(entry.page==='settings'){
      if(id==='settings.system')body.prepend(el('p','version-label','鲸鲸  '+app.version));
      if(data.settings)editor(state,body,data.direct,data.settings,patch=>sdk.settings.updateFields(patch));
      if(data.secure?.length){
        const group=el('div','protected-list');
        for(const descriptor of data.secure){
          const link=labelButton(descriptor.label,'right',()=>state.trusted(null,descriptor.path));
          link.dataset.field=descriptor.path;
          if(descriptor.hint)link.title=descriptor.hint;
          group.append(link);
        }
        section(body,'在鲸鲸中编辑',group);
      }
    }
    if(id==='persona.presets'){
      const rows=Array.isArray(data.presets)?data.presets:listOf(data.presets?.presets);
      const current=rows.find(item=>item.id===data.persona?.sourcePreset);
      const caption=data.persona?.name || current?.name || (data.persona?'手写人设':'当前人设');
      const name=el('div','line-copy',el('small','','当前使用'),el('strong','',caption));
      const portrait=el('img','preset-portrait');
      portrait.src='jingjing.png';portrait.alt='';
      const active=el('div','active-persona',portrait,name,
        labelButton('编辑人设','edit',()=>ui.open('persona.profile')));
      body.prepend(active);
      const table=el('div','preset-list');
      if(!rows.length)table.append(muted(data.presets?'暂无预设，可以将当前人设另存为预设。':'预设列表暂不可用。'));
      rows.forEach((item,index)=>{
        const row=controls.presetRow(item,index);
        if(item===current)row.classList.add('is-selected');
        table.append(row);
      });
      section(body,'可用预设',table);
    }
    if(data.persona&&layouts[id]){
      const source=data.persona.sourcePreset;
      editor(state,body,layouts[id],data.persona,patch=>sdk.persona.update(patch,source),source);
    }
    if(id==='stickers.gallery'&&data.gallery)gallery(state,body,data);
    if(data.voice && data.voice.supported!==false){
      if(id==='voice.delivery'){
        const specs=layouts[id].slice();
        if(data.voice.provider==='volcengine')specs.push(numeric('speed','语速倍率',.5,2,'',.05));
        editor(state,body,specs,data.voice,patch=>sdk.voice.update(patch));
      } else indicators(body,data.voice,[['provider','当前服务'],['model','语音模型'],['voice','已选音色']]);
    }
    if(data.publish)editor(state,body,layouts[id],data.publish,patch=>sdk.moments.update(patch));
    if(data.rules)editor(state,body,layouts[id],data.rules,patch=>sdk.reminders.updateSettings(patch));
    if(data.reminders){
      const records=el('div','sheet-stream');
      for(const item of data.reminders){
        const due=item.dueAt?new Date(item.dueAt).toLocaleString('zh-CN',{hour12:false}):'时间未知';
        const row=el('article','stream-row',el('div','line-copy',el('strong','',due),
          el('p','',item.text),el('small','',item.chatId)),el('span','sheet-badge',controls.statuses[item.status]||item.status));
        if(['pending','retrying'].includes(item.status))row.append(act('取消提醒',async()=>{
          await sdk.reminders.cancel(item.id);
          if(state.active())state.refresh();
        },'caution'));
        records.append(row);
      }
      if(!records.childElementCount)records.append(muted('当前没有提醒。'));
      section(body,'提醒列表',records);
    }
    if(data.feed){
      const stream=el('div','sheet-stream');
      for(const post of data.feed){
        stream.append(el('article','stream-row',el('div','line-copy',el('strong','',post.author||'未署名'),
          el('small','',post.time),el('p','',post.text||'图片动态'))));
      }
      if(!data.feed.length)stream.append(muted('还没有读取到动态。可以在本地缓存中刷新。'));
      section(body,'最近动态',stream);
    }
    if(data.connection)indicators(body,data.connection,[
      ['connected','桥接在线'],['wechatConnected','微信在线'],['uiaReady','界面自动化'],['listenerReady','消息监听']]);
    if(data.diagnostics){
      const d=data.diagnostics;
      if(id!=='status.usage')indicators(body,d,[['running','内核运行'],['ready','已就绪'],
        ['bridgeConnected','桥接在线'],['wechatConnected','微信在线'],['uptimeSeconds','运行秒数']]);
      if(id==='status.host'||id==='diagnostics.checks')indicators(body,d.bridge,[['uiaReady','界面自动化'],
        ['listenerReady','消息监听'],['lastSeenSeconds','心跳间隔（秒）']]);
      if(entry.page==='status'||id==='diagnostics.checks')indicators(body,d.counters,
        [['received','收到'],['replied','回复'],['sent','发出'],['failed','失败']]);
    }
    if(data.appearance)editor(state,body,layouts[id],data.appearance,patch=>sdk.settings.update(patch));
    if(id==='themes.installed'||entry.page==='plugins'){
      if(!model.loading||model.items.length)catalogue(state,body,model);
      else body.append(muted('正在读取本机和市场目录…'));
    }
    const visible=mainActions[id]||(entry.page==='plugins'?['install','details','manage','terms']:[]);
    const ops=el('div','sheet-ops');
    for(const key of visible){
      const command=model.actions.find(op=>op.action===key);
      if(command)ops.append(state.actionButton(command));
    }
    if(ops.childElementCount)body.append(ops);
    if(failed.length){
      const error=failed[0].error;
      const warning=el('div','sheet-notice',el('span','',issue(error)),act('重新读取',()=>state.refresh()));
      warning.setAttribute('role','status');
      body.append(warning);
    }
    const more=labelButton('打开完整编辑器','open',()=>state.trusted());
    more.title='在当前主题内打开完整编辑器';
    body.append(el('footer','sheet-footer',more));
    root.replaceChildren(body);
    if(state.focusPath){
      const el=Array.from(body.querySelectorAll('[data-field]')).find(input=>input.dataset.field===state.focusPath);
      if(el){
        el.focus({preventScroll:true});
        el.scrollIntoView({block:'center',behavior:smooth()?'smooth':'instant'});
      }
    }
  }

  function showCommands(state) {
    if(document.querySelector('dialog[open]'))return;
    const modal=el('dialog','modal sheet-menu');
    modal.setAttribute('aria-label',state.entry.label+'的全部操作');
    const dismiss=act('关闭',()=>modal.close());
    const list=el('div','sheet-menu-grid');
    modal.append(el('div','section-head',el('h2','',state.entry.label),dismiss),list);
    for(const command of state.model.actions)list.append(state.actionButton(command,()=>modal.close()));
    list.append(act('打开完整编辑器',()=>{modal.close();return state.trusted();}));
    modal.addEventListener('close',()=>modal.remove(),{once:true});
    document.body.append(modal);
    sdk.dialogs?.decorate?.(modal,'commands');
    modal.showModal();
  }

  let current;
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
      actionButton(command,dismiss){
        const b=act(command.label,()=>{dismiss?.();return state.invoke(command.action);});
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
      menu:async()=>{if(active())showCommands(state);},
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
      state.submit=state.reset=state.cleanup=null;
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
