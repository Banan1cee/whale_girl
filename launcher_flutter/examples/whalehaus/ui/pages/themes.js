'use strict';
{
  const {field, numeric, toggle} = window.WhaleFields;
  const layouts = {
    'themes.builtin':[field('theme','颜色模式','select',{options:[{value:'light',label:'浅色'},{value:'dark',label:'深色'}]}),
      toggle('monet','壁纸取色'),toggle('textHalo','文字描边'),
      numeric('backdropOpacity','背景不透明度',0,1,'',.01),numeric('surfaceOpacity','面板不透明度',0,1,'',.01)]
  };

  function panel(el,title, ...nodes) {
    return el('section','panel glass detail-panel',el('div','section-head',el('h2','',title)),...nodes);
  }
  function rows(el,entries) {
    return el('div','entries',...entries.map(([key,value]) =>
      el('div','entry',el('span','',key),el('b','',value ?? '—'))));
  }
  function showPrefs(host, ctx) {
    const {el, button, icon, prefs, controls, sdk, capabilities, app, reduced,
      savePref, changeNight, editDialogs, previewLayout, activeLayout, selectLayout} = ctx;
    const group = el('div','preferences');
    const switches = [
      ['night','深色模式','同步调整工作台和功能区的配色。'],
      ['still','减少动态效果',reduced.matches ? '系统已启用减少动态效果。' : '停用漂浮、回弹和切页动画。'],
      ['solid','降低透明度','加实玻璃底色，减少背景干扰。'],
      ['compact','收起侧栏文字','窄窗口会自动缩成图标栏。']
    ];
    const material = controls.choice('material',[[0,'晶透'],[1,'柔雾']],prefs.glassStyle,v=>savePref('glassStyle',v));
    material.setAttribute('aria-label','玻璃材质');
    group.append(el('div','material',el('b','','玻璃材质'),material));
    for (const [key,name,desc] of switches) {
      const {line,input}=controls.toggle(name,prefs[key],desc);
      input.dataset.pref=key;
      input.setAttribute('aria-checked',String(prefs[key]));
      line.prepend(icon(({still:'motion',solid:'eye',compact:'panel'})[key] || key));
      input.addEventListener('change',()=>{
        if (key==='night') changeNight(line);
        else savePref(key,input.checked);
      });
      group.append(line);
    }
    if (sdk.dialogs?.confirm && capabilities.dialogs) {
      const groupLabel=button('text-btn','预览弹窗');
      groupLabel.addEventListener('click',()=>previewLayout());
      const editButton=button('text-btn','自定义弹窗');
      editButton.prepend(icon('edit'));
      editButton.addEventListener('click',editDialogs);
      const layouts=controls.choice('popupLayout',[[0,'靠右'],[1,'等宽'],[2,'纵向']],activeLayout(),selectLayout);
      layouts.setAttribute('aria-label','弹窗按钮排列');
      if(!sdk.dialogs.catalog||!sdk.dialogs.resolve)editButton.hidden=true;
      group.append(el('div','material popup-layout',editButton,layouts,groupLabel));
    }
    const edit = button('text-btn','编辑快捷入口','action','edit');
    edit.append(icon('right'));
    const about = panel(el,'鲸鲸 · 玻璃构成', rows(el,[['主题版本','2.4.0'],['鲸鲸版本', app.version],
      ['主题接口',app.sdkVersion],['原创角色','上善无形']]),edit);
    // 角色插画独占布局空间，避免覆盖开关。
    const appearance = panel(el,'工作台外观',group);
    for (const card of [appearance,about]) {
      const art = el('div','pref-art');
      art.setAttribute('aria-hidden','true');
      card.append(art);
    }
    host.append(el('div','columns',appearance,about));
  }

  function themeRow({el, icon, state, act}, item) {
    const animation = item.startup;
    const caption = [item.builtIn ? '内置' : item.author, item.version && 'v'+item.version].filter(Boolean);
    const row = el('article','package-line',
      el('span','package-stamp',icon(animation ? 'play' : 'themes')),
      el('div','line-copy',el('strong','',item.name),el('small','',caption.join(' · '))));
    if (item.selected) {
      row.append(el('span','sheet-badge',animation ? '下次启动使用' : '使用中'));
    } else if (item.compatible===false) {
      row.append(el('span','sheet-badge','版本不兼容'));
    } else {
      const action=animation ? 'startup' : 'apply';
      row.append(act(animation ? '选择动画' : '使用主题',()=>state.invoke(action,item.id),'major'));
    }
    return row;
  }

  function showInstalled(ctx) {
    const {body, state, model, listOf, el, icon, act, muted} = ctx;
    const records = listOf(model.items);
    if (model.loading && !records.length) {
      body.append(muted('正在读取已安装的主题…'));
      return;
    }
    const list=el('div','package-list',el('h3','sheet-title','完整主题'));
    const native=model.summary.native
      ? el('span','sheet-badge','使用中')
      : act('恢复原生外观',()=>state.invoke('restore'));
    list.append(el('article','package-line',el('span','package-stamp',icon('themes')),
      el('div','line-copy',el('strong','','原生外观'),el('small','','随启动器提供')),native));
    for (const item of records) if (!item.startup) list.append(themeRow(ctx,item));

    list.append(el('h3','sheet-title','启动动画'));
    const animations=records.filter(item=>item.startup);
    for (const item of animations) list.append(themeRow(ctx,item));
    if (animations.every(item=>item.builtIn)) list.append(muted('可在插件市场下载独立启动页。'));
    body.append(list);
  }

  function load({id, sdk, get}) {
    if(id==='themes.builtin')get('appearance',()=>sdk.settings.get());
  }

  function renderPage(ctx) {
    const {id, state, body, data, sdk, editor} = ctx;
    if(data.appearance)editor(state,body,layouts[id],data.appearance,patch=>sdk.settings.update(patch));
    if(id==='themes.installed')showInstalled(ctx);
  }

  window.WhalePages.themes = {
    sections: {
      'themes.builtin': {
        formTitle: '原生主题设置',
        actions: ['backdrop','clearBackdrop','restore']
      },
      'themes.installed': {
        description: '完整主题立即生效。启动动画从下次打开鲸鲸时生效。',
        handled: ['apply','restore','startup']
      }
    },
    load,
    showPrefs,
    render: renderPage
  };
}
