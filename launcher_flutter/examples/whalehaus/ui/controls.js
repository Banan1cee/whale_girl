'use strict';
// 大面积固定材质共用现有光学库。控件保留库的高光、压感与弹簧，不为每个按钮创建位移图。
// 新宿主允许在内存中生成位移图。旧版的策略禁止 Worker，提前选择库的本地回退。
const themePolicy = document.querySelector('meta[http-equiv="Content-Security-Policy" i]')?.content;
window.LiquidGlassConfig = {
  autoInit: false,
  maxRefractive: 6, maxRefractiveAreaRatio: .82, bleed:false,
  worker: !!window.Worker && !!window.OffscreenCanvas &&
    (!themePolicy || /(?:^|;)\s*worker-src\s+blob:\s*(?:;|$)/i.test(themePolicy))
};
for (const e of document.querySelectorAll('#shell button.glass,#systemBar,.prism,.modal.glass')){
  e.dataset.glassTier='b';
}

window.createWhaleControls = function createWhaleControls(ui) {
  const {sdk, $, el, icon, button, toast, hint, label, update, getStatus, caps} = ui;
  const featureEntries = ui.features.map(f => ({
    page:f.page, name:f.label, words:f.id+' '+f.keywords, feature:f.id
  }));
  const fieldEntries = (ui.fields||[]).flatMap(f=>{
    const group=ui.features.find(g=>g.id===f.feature);
    return group ? [{page:group.page, name:f.label,
      words:f.path+' '+group.label,feature:f.feature,field:f.path}] : [];
  });
  const dialog = $('#workshop'), content = $('#workContent'), footer = $('#workActions');
  const issue = $('#workIssue'), closeButton = $('[data-close]',dialog);
  let session = 0, writing = false, dirty = false, discard;
  const explains = {
    PERSONA_CONFLICT:'当前人设已在别处切换。草稿仍在，请先复制需要的内容，再关闭并重新读取。',
    PERMISSION_DENIED:'该主题没有声明此项能力。',
    USER_CANCELLED:'已取消操作。',
    USER_ACTION_REQUIRED:'请点击对应的按钮执行操作。',
    ACTIVE_PRESET:'当前预设正在使用，请先切换预设。',
    THEME_INACTIVE:'主题已失效，请回到鲸鲸确认当前状态。',
    THEME_TIMEOUT:'等待超时，结果尚不确定。请先核对状态，避免重复提交。',
    INVALID_PARAMS:'鲸鲸拒绝了这些参数，请检查输入和当前选项。',
    BUSY:'鲸鲸正在处理其他请求，请稍后再试。',
    UNSUPPORTED_PLATFORM:'此平台暂时无法执行这项操作。'
  };
  function warn(text='') { issue.textContent = text; issue.hidden = !text; }
  function action(id,title,onClick,kind='minor') {
    const b = button(kind+' pill',title);
    b.dataset.op = id;
    b.addEventListener('click',()=>{ if (!writing) onClick(b); });
    return b;
  }
  function close(force=false) {
    if (writing) return;
    if (!dirty || force) { dialog.close(); return; }
    if (!discard) {
      discard = action('discard','放弃更改',()=>close(true),'text-btn danger');
      footer.prepend(discard);
    }
    warn('还有未提交的更改。可继续编辑，或选择「放弃更改」。');
    discard.focus();
  }
  function open(title,wide=false) {
    if (writing) return null;
    ++session;
    dirty = false;
    discard = null;
    warn();
    $('#workTitle').textContent = title;
    content.replaceChildren();
    footer.replaceChildren();
    dialog.classList.toggle('wide',wide);
    sdk.dialogs?.decorate?.(dialog,'workshop');
    if (!dialog.open) dialog.showModal();
    dialog.scrollTop = 0;
    content.scrollTop = 0;
    return session;
  }
  const current = ticket=>dialog.open && session === ticket;
  dialog.addEventListener('cancel',e=>{e.preventDefault();close();});
  dialog.addEventListener('close',()=>{
    if (dialog.open) return;
    ++session;
    content.replaceChildren();
    footer.replaceChildren();
    dirty = false;
  });
  content.addEventListener('input',e=>{
    if (!e.target.closest('[data-draft]')) return;
    dirty = true;
    if (discard) { discard.remove(); discard = null; }
    warn();
  });
  function pending(value) {
    writing = value;
    content.inert = value;
    closeButton.disabled = value;
    footer.inert = value;
    dialog.setAttribute('aria-busy',String(value));
  }
  // 所有业务请求都由按钮触发且串行等待宿主。超时不会用定时器重试写入。
  async function submit(run, message, after) {
    if (writing || !dialog.open) return;
    const ticket = session;
    pending(true);
    warn('正在提交…');
    try {
      await run();
    } catch (err) {
      if (current(ticket)) warn(explains[err?.code] || '鲸鲸未能完成操作。请核对状态，草稿已保留。');
      return;
    } finally { pending(false); }
    if (!current(ticket)) return;
    dirty = false;
    warn();
    if (after) after();
    else { close(true); toast(typeof message==='function'?message():message); }
    update();
  }
  function primary(name,run) {
    const b = action('submit',name,run,'primary');
    footer.append(b);
    sdk.dialogs?.decorate?.(dialog,'workshop');
    return b;
  }
  async function perform(run,message) {
    if (dialog.open) return submit(run,message);
    if (writing) return;
    writing=true;
    try {
      await run();
      toast(message);
      update();
    } catch (error) {
      toast(explains[error?.code] || '未能完成操作，请核对状态。');
    } finally { writing=false; }
  }
  async function load(title,read,render,wide=false) {
    const ticket = open(title,wide);
    const go = async()=>{
      if (!current(ticket)) return;
      warn();
      footer.replaceChildren();
      content.replaceChildren(el('p','muted','正在读取…'));
      try {
        const data = await read();
        if (!current(ticket)) return;
        content.replaceChildren();
        render(data);
        sdk.dialogs?.decorate?.(dialog,'workshop');
      } catch (e) {
        if (!current(ticket)) return;
        content.replaceChildren(el('p','muted',hint(e,'暂时无法读取，请确认鲸鲸正在运行。')));
        footer.replaceChildren(action('retry','重试',go));
      }
    };
    await go();
  }
  function choice(group,items,value,onChange,style='glass glass-segmented') {
    const div = el('div',style);
    div.setAttribute('role','radiogroup');
    div.setAttribute('aria-label',group);
    for (const [v,name] of items) {
      const input = el('input');
      input.type='radio'; input.name=group; input.value=String(v); input.checked=v===value;
      input.addEventListener('change',()=>{ if (input.checked) onChange(v); });
      div.append(el('label','',input,el('span','',name)));
    }
    return div;
  }
  function toggle(text,value,blurb='') {
    const input = el('input');
    input.type = 'checkbox';
    input.setAttribute('role','switch');
    input.setAttribute('aria-label',text);
    input.checked = value === true;
    const line = el('label','setting',el('span','',el('b','',text),
      blurb ? el('small','muted',blurb):null),el('span','glass-switch',input));
    return {line,input};
  }

  function fields(initialValues={},canEdit=true) {
    const form = el('div','edit-grid');
    form.dataset.draft = '';
    content.append(form);
    const items = new Map();
    function field(key,name,kind='text',options={}) {
      const before = initialValues[key];
      let input, line;
      if (kind==='switch') {
        ({input,line}=toggle(name,before,options.tip));
      } else {
        input = el(kind==='textarea' || kind==='select' ? kind : 'input','field');
        if (input.tagName==='INPUT') input.type = kind;
        if (kind==='select') {
          for (const [id,text] of options.choices || []) input.add(new Option(text,id));
        }
        if (kind==='textarea') input.rows=options.rows || 3;
        input.autocomplete='off';
        input.spellcheck=false;
        for (const k of ['required','maxLength','placeholder','min','max','step']) {
          if (options[k] != null) input[k]=options[k];
        }
        if (before!=null) input.value=String(before);
        line = el('label','field-row',el('b','',name),input,options.tip ? el('small','muted',options.tip):null);
      }
      if (options.wide || kind==='textarea' || kind==='switch') line.classList.add('wide');
      input.name=key;
      input.setAttribute('aria-label',name);
      input.disabled=!canEdit;
      form.append(line);
      items.set(key,{input,kind,before});
      return input;
    }
    function read(changedOnly=true) {
      const patch={};
      for (const [key,{input,kind,before}] of items) {
        if (input.disabled) continue;
        if (!input.checkValidity()) {
          input.reportValidity();
          return null;
        }
        const val = kind==='switch' ? input.checked : kind==='number' ?
          (input.value === '' ? null:input.valueAsNumber) : input.value;
        if ((before==null && (val==='' || val===null)) || (changedOnly && val===before)) continue;
        if (kind==='number' && !Number.isFinite(val)) {
          input.focus();
          warn('请填写有效的数值。');
          return null;
        }
        patch[key]=val;
      }
      return patch;
    }
    function save(run, label='保存更改', success='已保存', prepare=null, changedOnly=true) {
      if (!canEdit) {
        footer.append(el('span','muted','当前仅可查看'));
        return;
      }
      return primary(label,()=>{
        const patch = read(changedOnly);
        if (!patch || (prepare && prepare(patch)===false)) return;
        if (!Object.keys(patch).length) {warn('还没有更改。');return;}
        return submit(()=>run(patch),success);
      });
    }
    return {form,field,read,save};
  }
  function tune(feature,title,keys) {
    const list=ui.fields.filter(f=>f.feature===feature && f.direct && keys.includes(f.path));
    if (!list.length) return;
    load(title,()=>sdk.settings.readFields(list.map(f=>f.path)),data=>{
      const {field,save}=fields(data);
      for (const f of list) {
        const name=f.label+(f.unit && !f.label.includes(f.unit)?' ('+f.unit+')':'');
        field(f.path,name,f.kind==='bool'?'switch':'number',{
          min:f.min,max:f.max,step:f.integer?1:'any',placeholder:'保持当前设置',
          tip:f.max!=null && f.min!=null ? f.min+' – '+f.max : undefined
        });
      }
      save(patch=>sdk.settings.updateFields(patch),'保存修改','已保存设置');
    });
  }
  function runtimeMenu() {
    const summary=()=>window.WhaleRuntime.describe(getStatus()).title;
    const status=getStatus();
    open('运行控制');
    content.append(el('p','muted',status.busy ? '鲸鲸正在处理请求，请稍后再试。' :
      status.running ? '停止或重启期间，鲸鲸会暂停处理消息。':'鲸鲸当前未运行。'));
    if (!status.busy && caps.runtimeControl) {
      if (status.running) {
        footer.append(action('stop','停止',()=>submit(()=>ui.runRuntime('stop'),summary),'minor danger'));
        primary('重启鲸鲸',()=>submit(()=>ui.runRuntime('restart'),summary));
      } else {
        primary('启动鲸鲸',()=>submit(()=>ui.runRuntime('start'),summary));
      }
    }
  }
  function personaEditor() {
    load('当前人设',()=>sdk.persona.get(),data=>{
      const {form,field,save}=fields(data,caps.personaContentWrite);
      const section=t=>form.append(el('h3','wide',t));
      section('内在性格');
      field('name','名字','text',{maxLength:80});
      field('age','年龄','number',{min:0,max:150,step:1});
      field('job','职业','text',{maxLength:200,wide:true});
      field('personality','性格','textarea',{maxLength:4000});
      section('外观与经历');
      field('appearance','外观','textarea',{maxLength:4000});
      field('background','经历','textarea',{maxLength:12000});
      section('表达方式与上下文');
      field('privateMaxChars','私聊字数上限','number',{min:40,max:4000});
      field('groupMaxChars','群聊字数上限','number',{min:20,max:4000});
      field('maxBubbles','最多分几条消息','number',{min:1,max:8});
      field('emojiChance','颜文字用量（0 到 1）','number',{min:0,max:1,step:'any'});
      field('historyTurns','私聊历史条数','number',{min:4,max:400});
      field('groupHistoryTurns','群聊历史条数','number',{min:2,max:300});
      field('customPrompt','自定义补充','textarea',{maxLength:24000,rows:5});
      save(patch=>sdk.persona.update(patch,data.sourcePreset),'保存人设','人设已更新');
    },true);
  }
  function savePreset(item) {
    load(item ? '重命名预设':'另存为人设预设',()=>item || sdk.persona.get(),data=>{
      const {field,save}=fields({name:item?.name || ''});
      field('name','预设标题','text',{maxLength:40,required:true,wide:true,placeholder:'1 到 40 个字'});
      save(p=>item ? sdk.persona.presets.rename(item.id,p.name):sdk.persona.presets.create(p.name,data.sourcePreset),
        '保存预设','预设已保存',p=>{
          if (!Object.hasOwn(p,'name')) return true;
          p.name=p.name.trim();
          if (!p.name || /[\x00-\x1f]/.test(p.name)) {warn('请输入有效标题。');return false;}
        });
    });
  }
  // 原生删除流程会显示一次业务确认；在此直接传入已经选好的目标。
  function deletePreset(item) {
    return perform(async()=>{
      const data=await sdk.persona.get();
      if(item.id===data.sourcePreset)throw Object.assign(new Error(),{code:'ACTIVE_PRESET'});
      await sdk.persona.presets.delete(item.id);
    },'预设已删除');
  }
  function presetRow(item,i) {
    const info = {builtin:'内置',market:'市场',user:'自定义'};
    const row=el('div','record preset-row',el('span','idx',String(i+1).padStart(2,'0')),
      el('div','record-copy',el('b','',item.name),info[item.source]?el('small','muted',info[item.source]):null));
    const ops=el('div','actions');
    if (caps.personaPresetsWrite && item.source==='user') {
      ops.append(action('rename-preset','重命名',()=>savePreset(item),'text-btn'));
      if (caps.personaContentRead) ops.append(action('delete-preset','删除',()=>deletePreset(item),'text-btn danger'));
    }
    if (caps.personaWrite) ops.append(action('apply-preset','应用',()=>perform(()=>sdk.persona.select(item.id),'已应用预设')));
    if (ops.childElementCount) row.append(ops);
    return row;
  }
  function publication() {
    load('自动发表朋友圈',()=>sdk.moments.getSettings(),data=>{
      const {field,save}=fields(data);
      const master=field('featureEnabled','启用朋友圈发表','switch');
      const schedule=field('enabled','定时自动发表','switch',{tip:'定时开启后，鲸鲸将按规则自动发表。'});
      field('withImage','按情绪配一张图片','switch');
      field('interval','间隔（小时）','number',{min:.5,max:168,required:true,step:'any'});
      field('maxPerDay','每日上限（条）','number',{min:0,max:100,required:true,tip:'0 表示不限'});
      master.addEventListener('change',()=>{ if (!master.checked) schedule.checked=false; });
      schedule.addEventListener('change',()=>{ if (schedule.checked) master.checked=true; });
      save(p=>sdk.moments.update(p),'保存规则','自动发表规则已保存',p=>{
        // 宿主要求开启定时发表时一并确认总开关。
        if (p.enabled===true) p.featureEnabled=true;
      });
    });
  }
  function momentList() {
    load('最近的朋友圈',()=>sdk.moments.list({limit:100}),items=>{
      content.append(el('p','muted','来自最近一次读取的缓存，最多显示 100 条。'));
      if (!items.length) content.append(el('p','empty','暂无动态。请在「朋友圈 → 本地缓存」中读取。'));
      for (const row of items) content.append(el('article','feed',
        el('b','',row.author || '未知作者'),el('time','muted',row.time || ''),el('p','',row.text || '无文字内容')));
    },true);
  }

  function reminderSettings() {
    load('提醒规则',()=>sdk.reminders.getSettings(),data=>{
      const {field,save}=fields(data);
      field('enabled','开启提醒','switch');
      field('maxPerDay','每日上限（次）','number',{min:0,max:200,required:true,tip:'0 表示不限'});
      field('quietAfterMinutes','刚聊过先跳过（分钟）','number',{min:0,max:1440,required:true,tip:'0 表示不跳过'});
      save(p=>sdk.reminders.updateSettings(p),'保存规则','提醒规则已保存');
    });
  }
  function createReminder() {
    open('新建提醒');
    const pad=n=>String(n).padStart(2,'0');
    const local=d=>d.getFullYear()+'-'+pad(d.getMonth()+1)+'-'+pad(d.getDate())+'T'+pad(d.getHours())+':'+pad(d.getMinutes());
    const {field,save}=fields({chatType:'private',dueAt:local(new Date(Date.now()+3600000))});
    field('chatType','会话类型','select',{choices:[['private','私聊'],['group','群聊']]});
    field('chatId','目标会话 ID','text',{required:true,maxLength:120,placeholder:'微信内部 ID'});
    field('dueAt','提醒时间（本机时区）','datetime-local',{required:true,wide:true,min:local(new Date())});
    field('text','提醒内容','textarea',{required:true,maxLength:200,rows:3});
    content.append(el('p','muted','确认后，鲸鲸会在指定时间向目标会话发送提醒。请核对会话 ID。'));
    save(p=>sdk.reminders.create(p),'创建提醒','提醒已创建',p=>{
      p.chatId=p.chatId.trim();
      p.text=p.text.trim();
      if (!p.chatId || !p.text || /[\x00-\x1f]/.test(p.chatId)) {warn('请填写有效的会话 ID 和内容。');return false;}
      const date=new Date(p.dueAt);
      if (!Number.isFinite(date.valueOf()) || date.valueOf()<=Date.now() || p.dueAt!==local(date)) {
        warn('请指定未来的有效时间。');return false;
      }
      p.dueAt=date.valueOf();
    },false);
  }
  const statuses={pending:'待发送',sending:'发送中',retrying:'重试中',done:'已发送',failed:'发送失败',cancelled:'已取消',unconfirmed:'结果待确认'};
  function reminderList() {
    load('提醒列表',()=>sdk.reminders.list({limit:100}),items=>{
      if (!items.length) content.append(el('p','empty','暂时没有提醒。'));
      if (items.length===100) content.append(el('p','muted','已列出前 100 条提醒。'));
      for (const item of items) {
        const time=Number.isFinite(item.dueAt) && item.dueAt>0 ? new Date(item.dueAt).toLocaleString('zh-CN',{hour12:false}):'时间未知';
        const line=el('article','feed',el('b','',time),el('time','muted',statuses[item.status] || '状态未知'),
          el('p','',item.text || '未提供内容'),el('small','muted',item.chatId || '未提供目标'));
        if (caps.remindersWrite && ['pending','retrying'].includes(item.status)) {
          line.append(action('cancel-reminder','取消提醒',()=>{
            open('取消提醒');
            content.append(el('p','','取消 '+time+' 的提醒？'),el('p','muted',item.text));
            footer.append(action('back','返回列表',reminderList));
            primary('取消提醒',()=>submit(()=>sdk.reminders.cancel(item.id),'已取消提醒',reminderList)).classList.add('destructive');
          },'text-btn danger'));
        }
        content.append(line);
      }
    },true);
  }
  function voiceRules() {
    load('语音发送规则',()=>sdk.voice.getSettings(),data=>{
      if (!data.supported) {warn('当前平台不支持语音。');return;}
      const {field,save}=fields(data);
      field('enabled','启用语音发送','switch');
      field('privateChats','私聊','switch');
      field('groups','群聊','switch');
      field('probability','自动发送概率（%）','number',{min:0,max:100,step:'any',required:true});
      field('timeout','合成超时（秒）','number',{min:5,max:90,step:'any',required:true});
      if (data.provider==='volcengine') field('speed','语速倍率','number',{min:.5,max:2,step:'any',required:true,wide:true});
      save(p=>sdk.voice.update(p),'保存规则','语音规则已保存');
    });
  }
  function voiceCatalog() {
    load('模型与音色',async()=>[await sdk.voice.getSettings(),await sdk.voice.providers()],([data,providers])=>{
      const ticket=session;
      let version=0;
      const {field,save}=fields(data);
      const provider=field('provider','语音厂商','select',{wide:true,required:true});
      const model=field('model','语音模型','select',{wide:true,required:true});
      const voice=field('voice','音色','select',{wide:true,required:true});
      const ready=save(p=>sdk.voice.update(p),'应用音色','音色已保存',p=>{
        if (Object.keys(p).length) Object.assign(p,{provider:provider.value,model:model.value,voice:voice.value});
      });
      function options(control,choices,value) {
        control.replaceChildren(new Option(choices.length ? '请选择':'暂无可用选项',''));
        for (const c of choices) control.add(new Option(c.name || c.id,c.id));
        control.value=choices.some(c=>c.id===value)?value:'';
        control.disabled=!choices.length;
      }
      function reset(control) {
        control.replaceChildren(new Option('请先选择上一项',''));
        control.disabled=true;
      }
      async function getChoices(loadModels) {
        const seq=++version;
        warn();
        ready.disabled=true;
        if (loadModels) reset(model);
        reset(voice);
        if (!provider.value) return;
        const live=()=>current(ticket) && seq===version;
        try {
          if (loadModels) {
            model.replaceChildren(new Option('读取模型中…',''));
            const rows=await sdk.voice.models(provider.value);
            if (!live()) return;
            options(model,rows,provider.value===data.provider?data.model:'');
          }
          if (!model.value) return;
          voice.replaceChildren(new Option('读取音色中…',''));
          const rows=await sdk.voice.voices(provider.value,model.value);
          if (!live()) return;
          options(voice,rows,provider.value===data.provider && model.value===data.model ? data.voice:'');
          ready.disabled=!voice.value;
        } catch (e) {
          if (!live()) return;
          reset(loadModels && !model.value ? model:voice);
          warn(hint(e,'选项读取失败，请检查「语音 → 模型与音色」中的厂商配置。'));
        }
      }
      options(provider,providers.filter(p=>p.supported!==false),data.provider);
      provider.addEventListener('change',()=>getChoices(true));
      model.addEventListener('change',()=>getChoices(false));
      voice.addEventListener('change',()=>{ready.disabled=!voice.value;});
      footer.prepend(action('refresh-voices','重新读取',()=>getChoices(true),'text-btn'));
      getChoices(true);
    });
  }
  function baseAppearance() {
    load('内置外观',()=>sdk.settings.get(),data=>{
      content.append(el('p','muted','这些设置在恢复鲸鲸内置外观后生效。玻璃桌面的配色在「外观与主题」里调整。'));
      const {field,save}=fields(data,caps.settingsWrite);
      field('theme','内置配色','select',{wide:true,choices:[['light','浅色'],['dark','深色']]});
      field('monet','动态取色','switch');
      field('textHalo','文字光晕','switch');
      field('backdropOpacity','背景遮罩（0 到 1）','number',{min:0,max:1,step:'any',required:true});
      field('surfaceOpacity','面板不透明度（0 到 1）','number',{min:0,max:1,step:'any',required:true});
      save(p=>sdk.settings.update(p),'保存内置外观','已保存内置外观');
    });
  }

  const catalog = [], actions = new Map();
  function add(page,id,name,requires,run,words='') {
    const available = requires.every(k=>caps[k]);
    const item = {id,page,name,run,words,available};
    actions.set('@'+id,item);
    if (available) catalog.push(item);
  }
  add('status','power','运行控制',['runtimeControl'],runtimeMenu,'启动 停止 重启 内核');
  add('persona','edit-persona','编辑人设',['personaContentRead'],personaEditor,'性格 职业 名字 年龄 自定义补充 私聊 群聊 外观 经历');
  add('persona','create-preset','另存为预设',['personaContentRead','personaPresetsWrite'],()=>savePreset(),'新建预设');
  add('persona','presets','切换预设',['personaPresetsRead'],()=>load('人设预设',()=>sdk.persona.presets.list(),data=>{
    const items=Array.isArray(data)?data:data?.presets || [];
    content.append(...items.map(presetRow));
    if (!items.length) content.append(el('p','muted','没有可用的预设。'));
  }),'应用 删除 重命名');
  add('stickers','rescan','重新扫描',['stickersWrite'],()=>perform(()=>sdk.stickers.rescan(),'已请求重新扫描'),'图库 重扫');
  add('voice','voice-rules','语音规则',['voiceRead','voiceWrite'],voiceRules,'语音概率 超时 语速');
  add('voice','voice-choices','快速选音',['voiceRead','voiceWrite'],voiceCatalog,'厂商');
  add('moments','publication','发表规则',['momentsRead','momentsWrite'],publication,'自动发表 定时发布 配图');
  add('moments','feed','查看动态',['momentsContentRead'],momentList,'朋友圈缓存');
  add('reminders','new-reminder','新建提醒',['remindersWrite'],createReminder,'添加 定时');
  add('reminders','reminder-list','提醒列表',['remindersRead'],reminderList,'取消提醒');
  add('reminders','reminder-rules','提醒规则',['reminderSettingsRead','reminderSettingsWrite'],reminderSettings,'上限');
  add('bridge','restart-bridge','重启桥接',['bridgeControl'],()=>perform(()=>sdk.bridge.restart(),'已请求重启桥接'),'重新连接');
  add('diagnostics','runtime','运行控制',['runtimeControl'],runtimeMenu,'启动 停止 重启');
  add('settings','sampling','采样微调',['settingsFieldsRead','settingsFieldsWrite'],
    ()=>tune('settings.api.chat','采样微调',['deepseek.temperature','deepseek.maxTokens','deepseek.frequencyPenalty','deepseek.presencePenalty','deepseek.timeoutMs']),'温度 tokens');
  add('settings','pacing','群聊节奏',['settingsFieldsRead','settingsFieldsWrite'],
    ()=>tune('settings.advanced.group','群聊节奏',['group.cooldownSec','group.maxRepliesPerMinute','chat.messageSettleMs','chat.groupMaxBatchWaitMs']),'群聊冷却 回复间隔');
  add('settings','base','内置外观',['settingsRead'],baseAppearance,'取色 光晕 透明度');
  const directKeys=new Map();
  for (const feature of ui.features) {
    const paths=ui.fields.filter(f=>f.feature===feature.id && f.direct &&
      ['bool','num','slider','sliderInput'].includes(f.kind)).map(f=>f.path);
    if (!paths.length || feature.page!=='settings')continue;
    const id='adjust-'+feature.id;
    directKeys.set(feature.id,id);
    add(feature.page,id,feature.label+'微调',['settingsFieldsRead','settingsFieldsWrite'],
      ()=>tune(feature.id,feature.label,paths),paths.join(' '));
  }
  function shortcuts(page, ids, feature) {
    const direct=directKeys.get(feature);
    if (direct)ids=[direct,...(ids||[]).filter(id=>!['sampling','pacing'].includes(id))];
    const list=el('div','actions operations');
    for (const op of catalog.filter(o=>o.page===page && (!ids || ids.includes(o.id)))) {
      const b=action(op.id,op.id===direct?'微调':op.name,op.run,'glass');
      b.dataset.glassInteractive='';
      b.dataset.glassTier='b';
      b.prepend(icon(({ 'new-reminder':'plus','create-preset':'plus','restart-bridge':'refresh',
        rescan:'refresh',feed:'eye','reminder-list':'calendar',runtime:'power','voice-choices':'voice'})[op.id] || 'edit'));
      list.append(b);
    }
    return list;
  }
  function results(term,scope,keys,pages) {
    const match=val=>!term || val.toLowerCase().includes(term);
    const entries=keys.filter(k=>match([label(k),pages[k][1],k].join(' '))).map(page=>({page,name:label(page)}));
    const extra=items=>items.filter(a=>match([a.name,a.words || '',label(a.page)].join(' ')));
    if (term) {
      const all=scope==='features' ? extra([...featureEntries,...fieldEntries]) : scope==='actions' ? extra(catalog) :
        [...extra(featureEntries),...extra(fieldEntries),...entries,...extra(catalog)];
      const rank=x=>x.field?.toLowerCase()===term || x.feature?.toLowerCase()===term && !x.field ? -1 :
        x.name.toLowerCase()===term?0:x.name.toLowerCase().includes(term)?1:2;
      return all.sort((a,b)=>rank(a)-rank(b));
    }
    if (scope==='features') return featureEntries;
    if (scope==='actions') return catalog;
    return entries;
  }
  return {choice,toggle,shortcuts,results,catalog,actions,close,runtimeMenu,presetRow,statuses};
};
