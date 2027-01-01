'use strict';
{
  function packageRow({state, el, icon, act}, item) {
    const {id,name,installed,theme,enabled,compatible}=item;
    const caption=[item.builtIn?'内置':item.author,item.version && 'v'+item.version,
      compatible===false && '版本不兼容',installed && '已安装'].filter(Boolean).join(' · ');
    const row=el('article','package-line',el('span','package-stamp',icon(theme?'themes':'plugins')),
      el('div','line-copy',el('strong','',name),el('small','',caption)));
    if (state.id==='plugins.personas') {
      row.append(act(installed?'管理人设':'安装人设',()=>state.invoke('managePersona',id)));
    } else if (installed) {
      if (!theme) row.append(act(enabled?'停用':'启用',()=>state.invoke('toggleItem',id)));
      row.append(act('卸载',()=>state.invoke('uninstall',id),'caution'));
    } else if (state.id==='plugins.stickers') {
      row.append(act('查看详情',()=>state.invoke('details')));
    } else if (compatible!==false) {
      row.append(act('安装',()=>state.invoke('installFromMarket',id),'major'));
    }
    return row;
  }

  function renderPage(ctx) {
    const {state, model, body, el, act, listOf, section, muted} = ctx;
    const records=listOf(model.items);
    if (model.loading && !records.length) {
      body.append(muted('正在读取本机和市场目录…'));
      return;
    }
    if (model.summary.accepted===false) {
      section(body,'使用插件市场',muted('首次打开需要阅读并确认使用须知。'),
        act('阅读并确认',()=>state.trusted(),'major'));
      return;
    }

    const search=el('input','sheet-input package-search');
    search.type='search';
    search.placeholder='按名称或作者搜索';
    search.setAttribute('aria-label',search.placeholder);
    const list=el('div','package-list');
    const switcher=el('div','sheet-switcher');
    let filter='全部';
    function refreshList() {
      const query=search.value.trim().toLowerCase();
      const matches=records.filter(item=>{
        if (filter!=='全部' && (item.installed?'已安装':'可下载')!==filter) return false;
        return [item.name,item.author,item.id].join(' ').toLowerCase().includes(query);
      });
      list.replaceChildren(...matches.map(item=>packageRow(ctx,item)));
      if (!matches.length) list.append(muted(query?'没有匹配的包。':
        filter==='已安装'?'还没有安装此类包。':'暂时没有可用的市场条目。'));
    }
    function changeFilter(label) {
      filter=label;
      for (const option of switcher.children) option.setAttribute('aria-pressed',String(option.textContent===label));
      refreshList();
    }
    for (const label of ['全部','已安装','可下载']) switcher.append(act(label,()=>changeFilter(label)));
    search.addEventListener('input',refreshList);
    body.append(el('div','sheet-utils',switcher,search),list);
    changeFilter('全部');
  }

  window.WhalePages.plugins = {
    sections: {
      'plugins.themes': {
        description: '在这里下载、更新或卸载文件。启用主题和启动动画请前往「外观与主题」。',
        editor: '管理主题文件'
      },
      'plugins.overview': {
        overview: [['enabled','插件服务','已启用','未启用'],['offline','目录来源','本地缓存','在线目录']],
        primary: ['install','安装本地包'],
        actions: ['manage','terms']
      }
    },
    render: renderPage
  };
}
