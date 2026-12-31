'use strict';
// 原始样式、用户偏好和编辑中的草稿分开，关闭编辑器不会影响已经打开的页面。
window.openDialogStudio = ({sdk,el,button,icon,night,current,layout,opacity,preview,save}) => {
  if (document.querySelector('#dialogStudio')) return;
  const base=sdk.dialogs.defaults('confirm',night);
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
  sdk.dialogs.decorate(dialog,'studio',night,{width:880,padding:24});
  document.body.append(dialog);
  const roles={confirm:'确定',cancel:'取消',danger:'删除'};
  const shapes={solid:'实线',double:'双线',dashed:'虚线',dotted:'点线',none:'无边框'};
  const icons={none:'无图标',check:'对勾',close:'关闭',back:'返回',next:'前进',save:'保存',
    edit:'编辑',trash:'删除',info:'信息',warning:'提醒',star:'星形',heart:'爱心',add:'新增',
    refresh:'刷新',bolt:'闪电',download:'下载',settings:'设置',palette:'调色',search:'搜索',lock:'锁',circle:'圆点'};
  const names=['边框与背景','文字','按钮'];
  let draft=JSON.parse(JSON.stringify(current)),tab=0,role='confirm',busy=false;
  const merge=(base,patch)=>{
    const result={...base,...patch};
    for(const field of ['title','body','button','confirm','cancel','danger']) {
      result[field]={...base[field],...patch[field]};
    }
    return result;
  };
  function active() {
    const result=merge({...base,layout,opacity,borderStyle:'solid'},draft);
    for(const name of Object.keys(roles)){
      result[name]={icon:'none',text:'{text}',...result.button,...result[name]};
    }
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
    const danger=tab===2&&role==='danger';
    const textIssue=['title','body'].some(key=>[style.surface,style.surfaceEnd]
      .some(bg=>bg&&contrast(style[key].color,bg)<4.5));
    const invalid=Object.entries(roles).find(([name])=>contrast(style[name].color,style[name].surface)<4.5);
    issue.textContent=textIssue?'文字与背景太接近':invalid?invalid[1]+'按钮对比度不足':'';
    trial.disabled=apply.disabled=!!issue.textContent||busy;
    const heading=el('h2','',danger?'删除预设':'另存为预设');
    const message=el('p','',danger?'确认删除当前预设吗？':'将当前设置保存为一份新的预设。');
    message.dataset.whaleBody='';
    const row=el('footer','');
    for(const name of ['cancel',danger?'danger':'confirm']){
      const item=button('pill',roles[name]);
      item.tabIndex=-1;
      item.dataset.whaleRole=name;
      row.append(item);
    }
    sample.replaceChildren(heading,message,row);
    sample.inert=true;
    sdk.dialogs.decorate(sample,'studioSample',night,{...style,width:370,padding:18,blur:0});
  }
  function modify(key,v) {
    const parts=key.split('.');
    let parent=draft;
    if(parts.length===2)parent=draft[parts[0]]??={};
    if(v==='')delete parent[parts.at(-1)];
    else parent[parts.at(-1)]=v;
    renderSample();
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
      control.maxLength=40;
      control.placeholder=roles[role];
      control.value=value==='{text}'?'':value;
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
    fields.replaceChildren();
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
        const fonts=['Microsoft YaHei UI','Microsoft YaHei','Segoe UI','SimSun'];
        items(label+'字体',part+'.family',Object.fromEntries(fonts.map(f=>[f,f])),fonts[0]);
        items(label+'颜色',part+'.color','color');
        items(label+'字号',part+'.size',[10,32,1]);
        items(label+'粗细',part+'.weight',[100,900,100]);
        items(label+'对齐',part+'.align',{start:'左对齐',center:'居中',end:'右对齐'},'start');
      }
    }else{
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
    }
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
  trial.onclick=()=>preview(active(),tab===2&&role==='danger');
  reset.onclick=()=>{draft={};bind();};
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
