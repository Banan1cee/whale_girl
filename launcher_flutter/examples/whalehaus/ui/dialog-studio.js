'use strict';
// 原始样式、用户偏好和编辑中的草稿分开，关闭编辑器不会影响已经打开的页面。
window.openDialogStudio = ({sdk,el,button,icon,night,current,layout,opacity,preview,save}) => {
  if (document.querySelector('#dialogStudio')) return;
  const title=el('h2','','自定义弹窗');
  title.id='studioTitle';
  const close=button('icon-btn',null);
  close.append(icon('close'));
  close.setAttribute('aria-label','关闭自定义弹窗');
  const badge=el('span','studio-mode',night?'深色模式':'浅色模式');
  const head=el('header','studio-head',title,badge,close);
  const tabs=el('nav','studio-tabs');
  tabs.setAttribute('aria-label','样式选项');
  const fields=el('div','studio-fields');
  const sample=el('div','studio-sample');
  const display=el('div','studio-display',sample);
  const trial=button('text-btn','预览弹窗');
  trial.prepend(icon('eye'));
  const stage=el('section','studio-stage',display,trial);
  const panel=el('div','studio-panel',tabs,fields);
  const cancel=button('minor pill','取消');
  const apply=button('studio-save pill','保存样式');
  const reset=button('text-btn','恢复默认');
  const issue=el('span','studio-issue');
  issue.setAttribute('role','alert');
  const actions=el('div','studio-ops',reset,issue,cancel,apply);
  const dialog=el('dialog','modal',head,el('div','studio-grid',stage,panel),actions);
  dialog.id='dialogStudio';
  dialog.setAttribute('aria-labelledby',title.id);
  // 编辑器保留自己的关闭和保存文案，确保长标题或特殊按钮布局始终可以撤销。
  sdk.dialogs.decorate(dialog,'studio',night,{width:880,padding:24},true);
  document.body.append(dialog);
  const roles={confirm:'确定',cancel:'取消',danger:'删除'};
  const shapes={solid:'实线',double:'双线',dashed:'虚线',dotted:'点线',none:'无边框'};
  const icons={none:'无图标',check:'对勾',close:'关闭',back:'返回',next:'前进',save:'保存',
    edit:'编辑',trash:'删除',info:'信息',warning:'提醒',star:'星形',heart:'爱心',add:'新增',
    refresh:'刷新',bolt:'闪电',download:'下载',settings:'设置',palette:'调色',search:'搜索',lock:'锁',circle:'圆点'};
  const names=['边框与背景','文字','按钮','高级'];
  const routes={
    confirm:'普通确认',danger:'危险操作',prompt:'输入框',picker:'目标选择',close:'关闭鲸鲸',
    contacts:'联系人',owners:'绑定主人',permissions:'插件权限',pluginDisclaimer:'市场声明',
    pluginChoice:'插件调色',update:'版本更新',announcement:'单条公告',announcementCenter:'公告中心',
    link:'外部链接',bridgeScope:'发言范围',bridgeContacts:'黑白名单',diagnostics:'记忆备份',
    moments:'评论白名单',momentsContacts:'朋友圈联系人',delivery:'最近发图',recognition:'批量识别',
    stickerMeaning:'编辑表情含义',stickerMatch:'智能选图',packExport:'分享表情包',packPreview:'预览表情包',
    menu:'菜单',alert:'提示',editor:'编辑器',commands:'命令',choice:'选项',search:'搜索',
    shortcuts:'快捷入口',about:'关于',workshop:'工作台工具'
  };
  const groups={
    style:'窗口与动效',title:'标题',body:'正文',caption:'辅助文字',input:'输入框',menu:'菜单',
    header:'顶栏',footer:'底栏',button:'通用按钮',confirm:'确定按钮',cancel:'取消按钮',danger:'危险按钮',
    actions:'指定按钮',labels:'替换标签',checkbox:'复选框',dropdown:'下拉框',slider:'滑杆',chip:'选项标签',
    switch:'开关',progress:'进度条'
  };
  const captions={
    surface:'背景颜色',surfaceEnd:'渐变终点',border:'边框颜色',borderWidth:'边框粗细',corner:'圆角',
    padding:'内边距',angle:'渐变角度',opacity:'不透明度',blur:'背景模糊',shadow:'阴影颜色',
    elevation:'阴影高度',shadowOpacity:'阴影浓度',barrier:'遮罩颜色',barrierOpacity:'遮罩浓度',
    width:'窗口宽度',inset:'外边距',gap:'内容间距',divider:'分割线颜色',dividerWidth:'分割线粗细',
    accent:'强调色',muted:'辅助色',dangerColor:'警示色',position:'弹出位置',motion:'过渡方式',duration:'时长 / 毫秒',
    layout:'按钮排列',actionGap:'按钮间距',actionAlign:'按钮对齐',reverse:'反转顺序',borderStyle:'边框形状',
    titleGap:'标题间距',anchor:'色带位置',stripe:'色带颜色',stripeWidth:'色带宽度',bodyPadding:'正文边距',
    color:'文字颜色',family:'字体',size:'字号',weight:'字重',lineHeight:'行高',letterSpacing:'字间距',
    align:'对齐',italic:'斜体',height:'高度',minWidth:'最小宽度',hover:'悬停颜色',pressed:'按下颜色',
    focus:'焦点颜色',disabled:'禁用底色',disabledColor:'禁用文字色',icon:'图标',iconSize:'图标尺寸',
    text:'显示文字',iconColor:'图标颜色',iconPosition:'图标位置',hint:'提示文字色',cursor:'光标颜色',
    label:'标签颜色',selected:'选中颜色',radius:'圆角',style:'样式',trackHeight:'轨道粗细',thumbRadius:'滑块半径',
    tapTarget:'点击区域',thickness:'粗细'
  };
  const options={
    ...shapes,none:'无',topLeft:'左上',topRight:'右上',bottomLeft:'左下',bottomRight:'右下',center:'居中',
    left:'左侧',right:'右侧',top:'顶部',bottom:'底部',start:'起始',end:'末尾',fade:'淡入',scale:'缩放',
    slideUp:'向上滑入',slideDown:'向下滑入',slideLeft:'向左滑入',slideRight:'向右滑入',
    row:'左右等宽',wrap:'自动换行',stack:'纵向',spaceAround:'均匀留白',spaceBetween:'两端对齐',
    box:'方框',switch:'开关',shrink:'紧凑',padded:'宽松',true:'开启',false:'关闭'
  };
  const scope=el('select','studio-scope');
  const byTitle=el('input','studio-key');
  scope.setAttribute('aria-label','应用范围');
  scope.add(new Option('全部弹窗','all'));
  scope.add(new Option('按原标题','byTitle'));
  byTitle.setAttribute('aria-label','弹窗原标题');
  byTitle.maxLength=120;
  byTitle.placeholder='输入原来的弹窗标题';
  byTitle.hidden=true;
  const range=el('div','studio-range',el('span','','应用到'),scope,byTitle);
  panel.prepend(range);
  let draft=JSON.parse(JSON.stringify(current)),tab=0,role='confirm',busy=false;
  let catalog,group='style',command='确定',label='名称',snapshot;
  const safeKey=value=>value.trim()&&!['__proto__','constructor','prototype'].includes(value)
    && !/[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]/.test(value);
  const path=()=>scope.value==='all'?[]:scope.value==='byTitle'?['byTitle',byTitle.value.trim()]:['variants',scope.value];
  const read=(node,keys)=>keys.reduce((obj,k)=>obj&&Object.hasOwn(obj,k)?obj[k]:undefined,node);
  const inDanger=()=>scope.value==='danger'||(tab===2&&role==='danger')||(tab===3&&group==='danger');
  const sampleTitle=()=>scope.value==='byTitle'?byTitle.value.trim():(routes[scope.value]||(inDanger()?'删除预设':'另存为预设'));
  const sampleId=()=>['all','byTitle'].includes(scope.value)?(inDanger()?'danger':'confirm'):scope.value;
  const samplePrimary=()=>tab===3&&group==='actions'&&command?command:(inDanger()?'删除':'确定');
  function active() {
    if(snapshot)return snapshot;
    const shared={layout,opacity,borderStyle:'solid'};
    const style=night?{...shared,dark:draft}:{...shared,...draft};
    const result=sdk.dialogs.resolve({dark:night,style},sampleId(),sampleTitle());
    for(const name of Object.keys(roles)){
      result[name]={icon:'none',text:'{text}',...result.button,...result[name]};
    }
    snapshot=result;
    return result;
  }
  const rgb=color=>'#'+color.slice(-6);
  function contrast(a,b) {
    const luminance=hex=>[1,3,5].reduce((n,i,k)=>{
      const c=parseInt(rgb(hex).slice(i,i+2),16)/255;
      return n+[.2126,.7152,.0722][k]*(c<=.04045?c/12.92:((c+.055)/1.055)**2.4);
    },0);
    const x=luminance(a),y=luminance(b);
    return (Math.max(x,y)+.05)/(Math.min(x,y)+.05);
  }
  function renderSample() {
    const style=active();
    const danger=inDanger();
    const textIssue=['title','body'].some(key=>[style.surface,style.surfaceEnd]
      .some(bg=>bg&&contrast(style[key].color,bg)<4.5));
    const invalid=Object.entries(roles).find(([name])=>contrast(style[name].color,style[name].surface)<4.5);
    const empty=scope.value==='byTitle'&&!safeKey(byTitle.value.trim());
    const keyIssue=fields.querySelector('input:invalid');
    fields.inert=empty;
    issue.textContent=empty?'请填写原标题':keyIssue?'请检查色值或数值范围':textIssue?'文字与背景太接近':
      invalid?invalid[1]+'按钮对比度不足':'';
    trial.disabled=apply.disabled=!!issue.textContent||busy;
    const heading=el('h2','',sampleTitle()||'弹窗标题');
    const header=el('header','',heading);
    header.dataset.whaleHeader='';
    const message=el('p','',danger?'确认删除当前预设吗？':'将当前设置保存为一份新的预设。');
    message.dataset.whaleBody='';
    const row=el('footer','');
    for(const name of ['cancel',danger?'danger':'confirm']){
      const item=button('pill',name==='cancel'?'取消':samplePrimary());
      item.tabIndex=-1;
      item.dataset.whaleRole=name;
      row.append(item);
    }
    sample.replaceChildren(header,message);
    if(scope.value==='prompt'||tab===3&&group==='input'){
      const box=el('input','studio-input');
      box.value='午后的鲸鲸';
      sample.append(box);
    }
    sample.append(row);
    sample.inert=true;
    sdk.dialogs.decorate(sample,'studioSample',night,{...style,width:370,padding:18,blur:0},true);
  }
  function edit(keys,value) {
    const all=[...path(),...keys];
    if(!all.every(safeKey))return;
    const parents=[draft];
    let node=draft;
    for(const key of all.slice(0,-1)){
      if(!Object.hasOwn(node,key))node[key]={};
      node=node[key];
      parents.push(node);
    }
    if(value==null||value==='') {
      delete node[all.at(-1)];
      for(let i=parents.length-1;i>0&&Object.keys(parents[i]).length===0;i--){
        delete parents[i-1][all[i-1]];
      }
    }else node[all.at(-1)]=value;
    snapshot=undefined;
    renderSample();
  }
  function modify(key,v) {edit(key.split('.'),v);}
  function addKey(name,value,choices,update){
    const input=el('input');
    input.type='text';input.maxLength=120;input.value=value;
    input.setAttribute('aria-label',name);
    const list=el('datalist');
    list.id='studio-keys';
    for(const item of choices)list.append(new Option(item,item));
    input.setAttribute('list',list.id);
    input.onchange=()=>{
      const next=input.value.trim();
      if(!safeKey(next)){input.value=value;return;}
      update(next);
      bind();
    };
    fields.append(el('label','studio-row',el('span','studio-name',name),input),list);
  }
  function editProperty(keys,rule,name) {
    const key=keys.at(-1);
    const at=()=>read(draft,[...path(),...keys]);
    const baseline=read(active(),keys);
    const isRange=Array.isArray(rule)&&rule.length===2&&rule.every(Number.isFinite);
    const isEnum=Array.isArray(rule)&&!isRange;
    const fieldName=key==='size'&&group==='checkbox'?'方框尺寸':name;
    const input=el(isEnum||rule==='bool'?'select':'input');
    const row=el('div','studio-row studio-item',el('span','studio-name',fieldName));
    const undo=button('studio-undo','还原');
    undo.setAttribute('aria-label','还原'+fieldName);
    undo.disabled=at()===undefined;
    undo.onclick=()=>{
      const scroll=fields.scrollTop;
      edit(keys,undefined);bind();
      fields.scrollTop=scroll;
    };
    const set=v=>{edit(keys,v);undo.disabled=at()===undefined;};
    const initial=at()??baseline;
    input.setAttribute('aria-label',fieldName);
    input.dataset.path=JSON.stringify(keys);
    if(isEnum||rule==='bool'){
      const labels=key==='icon'?icons:key==='iconPosition'?{start:'文字左侧',end:'文字右侧'}:options;
      input.add(new Option('跟随主题',''));
      for(const opt of rule==='bool'?[true,false]:rule){
        input.add(new Option(labels[opt]??String(opt),String(opt),false,opt===initial));
      }
      input.onchange=()=>set(input.value===''?'':rule==='bool'?input.value==='true':
        typeof rule[0]==='number'?Number(input.value):input.value);
    }else if(isRange){
      input.type='number';
      [input.min,input.max]=rule;
      input.step=['corner','duration'].includes(key)?'1':'any';
      input.placeholder=rule.join(' – ');
      input.value=initial??'';
      input.title=fieldName+' · '+rule.join(' – ');
      input.oninput=()=>{
        if(input.validity.valid)set(input.value===''?'':input.valueAsNumber);
        else renderSample();
      };
      input.onchange=()=>{if(!input.validity.valid){input.value=at()??baseline??'';renderSample();}};
    }else if(rule==='color'){
      input.type='color';
      input.value=rgb(initial||active().accent).toLowerCase();
      const hex=el('input','studio-hex');
      hex.type='text';hex.maxLength=9;
      hex.pattern='#?([a-fA-F0-9]{6}|[a-fA-F0-9]{8})';
      hex.setAttribute('aria-label',fieldName+'色值');
      hex.placeholder='自动';
      hex.value=initial??'';
      hex.oninput=()=>{
        if(!hex.validity.valid){renderSample();return;}
        const color=hex.value||baseline||active().accent;
        input.value=rgb(color).toLowerCase();
        set(hex.value);
      };
      input.oninput=()=>{hex.value=input.value.toUpperCase();set(hex.value);};
      row.append(hex);
    }else{
      input.type='text';
      input.maxLength=({label:40,titleText:120,bodyText:512,translation:160})[rule]||120;
      input.value=initial??'';
      input.placeholder=rule==='translation'?'新的标签文字':'{text} 代表原文';
      input.oninput=()=>set(input.value.trim());
    }
    row.append(input,undo);
    fields.append(row);
  }
  function details() {
    if(!catalog){
      fields.append(el('p','studio-help','正在读取启动器支持的属性…'));
      return;
    }
    const selector=el('select');
    selector.setAttribute('aria-label','编辑对象');
    for(const [key,name] of Object.entries(groups))selector.add(new Option(name,key,false,group===key));
    selector.onchange=()=>{group=selector.value;bind();fields.querySelector('select')?.focus();};
    fields.append(el('label','studio-row',el('span','studio-name','编辑对象'),selector));
    const source=active();
    if(group==='labels'){
      addKey('原始标签',label,Object.keys(source.labels||{}),v=>{label=v;});
      editProperty(['labels',label],'translation','替换文字');
      return;
    }
    if(group==='actions')addKey('原名或 ID',command,
      [...new Set(['确定','取消','保存','关闭','close',...Object.keys(source.actions||{})])],v=>{command=v;});
    const control=catalog.controls[group];
    const route=group==='actions'?['actions',command]:group==='style'?[]:control?['controls',group]:[group];
    const definition=group==='style'?'style':group==='actions'?'button':control||catalog.style[group];
    for(const [key,rule] of Object.entries(catalog[definition])){
      if(typeof rule==='string'&&(Object.hasOwn(catalog,rule)||rule==='labels'||rule==='actions'))continue;
      editProperty([...route,key],rule,captions[key]||key);
    }
  }
  const items=(name,key,options,defaultValue,onChange) => {
    const value=key.split('.').reduce((v,k)=>v?.[k],active())??defaultValue;
    const control=el(options&&typeof options==='object'&&!Array.isArray(options)?'select':'input');
    const output=el('output');
    const caption=el('span','studio-name',name);
    if(control.tagName==='SELECT'){
      for(const [id,label] of Object.entries(options))control.add(new Option(label,id,false,id===value));
    }else if(Array.isArray(options)){
      control.type='range';
      [control.min,control.max,control.step]=options;
      control.value=value;
      output.textContent=value;
    }else if(options==='color'){
      control.type='color';
      control.value=rgb(value).toLowerCase();
      output.textContent=control.value.toUpperCase();
    }else{
      control.type='text';
      control.maxLength=key==='title.text'?120:key==='body.text'?512:40;
      control.placeholder=key==='title.text'||key==='body.text'?'{text} 代表原文':roles[role];
      control.value=value==='{text}'?'':value??'';
    }
    control.setAttribute('aria-label',name);
    control.dataset.prop=key;
    control.addEventListener(control.tagName==='SELECT'?'change':'input',()=>{
      const v=control.type==='range'?Number(control.value):control.value;
      output.textContent=control.type==='color'?v.toUpperCase():String(v);
      if(onChange)onChange(v);
      else modify(key,control.type==='text'?v.trim():v);
    });
    const color=options==='color';
    const group=el('label','studio-row',caption);
    if(color)group.append(output);
    group.append(control);
    if(Array.isArray(options))group.append(output);
    fields.append(group);
  };
  function bind() {
    snapshot=undefined;
    reset.textContent=scope.value==='all'?'恢复默认':'还原此窗口';
    fields.replaceChildren();
    fields.scrollTop=0;
    [...tabs.children].forEach((node,i)=>node.setAttribute('aria-pressed',String(i===tab)));
    if(tab===0){
      items('边框形状','borderStyle',shapes);
      items('边框颜色','border','color');
      items('边框粗细','borderWidth',[0,6,.1]);
      items('窗口圆角','corner',[0,24,1]);
      items('渐变起点','surface','color');
      items('渐变终点','surfaceEnd','color');
      items('不透明度','opacity',[.72,1,.005]);
      items('背景模糊','blur',[0,30,1]);
    }else if(tab===1){
      for(const [part,label] of [['title','标题'],['body','正文']]) {
        items(label+'文字',part+'.text','text');
        const fonts=['Microsoft YaHei UI','Microsoft YaHei','Segoe UI','SimSun'];
        items(label+'字体',part+'.family',Object.fromEntries(fonts.map(f=>[f,f])),fonts[0]);
        items(label+'颜色',part+'.color','color');
        items(label+'字号',part+'.size',[10,32,1]);
        items(label+'粗细',part+'.weight',[100,900,100]);
        items(label+'对齐',part+'.align',{start:'左对齐',center:'居中',end:'右对齐'},'start');
      }
    }else if(tab===2){
      items('编辑按钮','role',roles,role,v=>{role=v;bind();fields.querySelector('select').focus();});
      items('按钮文字',role+'.text','text');
      items('图标',role+'.icon',icons);
      items('图标位置',role+'.iconPosition',{start:'文字左侧',end:'文字右侧'},'start');
      items('填充颜色',role+'.surface','color');
      items('文字颜色',role+'.color','color');
      items('边框颜色',role+'.border','color');
      items('边框形状',role+'.borderStyle',shapes,'solid');
      items('按钮圆角',role+'.corner',[0,48,1]);
      items('按钮高度',role+'.height',[24,76,1]);
    }else details();
    renderSample();
  }
  names.forEach((text,i)=>{
    const tabButton=button('',text);
    tabButton.onclick=()=>{tab=i;bind();};
    tabs.append(tabButton);
  });
  dialog.addEventListener('close',()=>dialog.remove(),{once:true});
  dialog.addEventListener('cancel',e=>{if(busy)e.preventDefault();});
  cancel.onclick=close.onclick=()=>{if(!busy)dialog.close();};
  scope.onchange=()=>{
    byTitle.hidden=scope.value!=='byTitle';
    bind();
    if(!byTitle.hidden)byTitle.focus();
  };
  byTitle.oninput=()=>bind();
  byTitle.setAttribute('list','studio-titles');
  const titles=el('datalist');
  titles.id='studio-titles';
  range.append(titles);
  function savedTitles(){
    titles.replaceChildren(...Object.keys(draft.byTitle||{}).map(name=>new Option(name,name)));
  }
  savedTitles();
  byTitle.onfocus=savedTitles;
  sdk.dialogs.catalog().then(schema=>{
    if(!dialog.isConnected)return;
    catalog=schema;
    for(const id of new Set([...schema.routes,'search','shortcuts','about','workshop'])){
      scope.add(new Option(routes[id]||id,id));
    }
    if(tab===3)bind();
  }).catch(()=>{
    tabs.lastElementChild.disabled=true;
    if(tab===3){tab=0;bind();}
  });
  trial.onclick=()=>preview(active(),inDanger(),{
    title:sampleTitle(),variant:sampleId(),confirm:samplePrimary(),
    prompt:scope.value==='prompt'||tab===3&&group==='input'
  });
  reset.onclick=()=>{
    const keys=path();
    if(keys.length&&keys[1]){
      if(draft[keys[0]])delete draft[keys[0]][keys[1]];
      if(draft[keys[0]]&&!Object.keys(draft[keys[0]]).length)delete draft[keys[0]];
    }else if(!keys.length)draft={};
    bind();
  };
  apply.onclick=async()=>{
    if(busy)return;
    busy=true;
    reset.disabled=apply.disabled=trial.disabled=cancel.disabled=close.disabled=true;
    panel.inert=true;
    try{
      await save(draft);
      dialog.close();
    }catch{
      issue.textContent='样式无效，请检查配色、文字或恢复默认。';
    }finally{
      busy=false;
      reset.disabled=apply.disabled=trial.disabled=cancel.disabled=close.disabled=false;
      panel.inert=false;
    }
  };
  bind();
  dialog.showModal();
};
