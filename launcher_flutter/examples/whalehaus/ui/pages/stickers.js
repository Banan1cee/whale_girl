'use strict';
{
  function load({id, sdk, get}) {
    if(id==='stickers.gallery'){
      get('gallery',()=>sdk.stickers.list({limit:100}));
      get('library',()=>sdk.stickers.getStatus());
    }
  }

  function renderPage(ctx) {
    const {id, state, body:root, data, sdk, el, icon, act, caps, listOf, muted, toast, issue} = ctx;
    if(id!=='stickers.gallery'||!data.gallery)return;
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
      if(caps.stickersPreview && typeof IntersectionObserver!=='undefined'){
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

  window.WhalePages.stickers = {
    sections: {
      'stickers.rules': {
        formTitle: '选图和发送',
        actions: ['pickDirectory','testSend'],
        extra: true
      },
      'stickers.packs': {
        description: '查看已安装的表情包，或从市场导入新内容。',
        overview: [['installed','已安装'],['online','鲸鲸内核','在线','离线'],['pending','待处理']],
        actions: ['importLocal','previewPack','togglePack','uninstallPack']
      },
      'stickers.gallery': {
        actions: ['select','recent','createCategory','match'],
        shortcuts: ['rescan'],
        primary: ['add','添加图片'],
        editor: '管理图库和分类'
      }
    },
    load,
    render: renderPage
  };
}
