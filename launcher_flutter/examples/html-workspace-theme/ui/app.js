/// <reference path="../.whale-dev/whale.d.ts" />
'use strict';
(async () => {
  const title=document.querySelector('h1');
  const message=document.querySelector('output');
  const showError=code=>{
    message.textContent=code==='USER_CANCELLED'?'已取消':code==='SAVE_PENDING'?
      '请先检查尚未保存的修改。':'暂时无法完成操作（'+code+'）';
  };
  try {
    await whale.ready();
    // 候选阶段只能建立页面，激活之后才能调用业务接口。
    await whale.theme.ready();
    const [features,route]=await Promise.all([
      whale.features.list(), whale.navigation.getCurrent()
    ]);
    const last=new Map();
    const ui=await whale.features.bind(document,{accent:'#184FDF',flat:true});
    const showPage=async page=>{
      const id=last.get(page)||features.find(item=>item.page===page)?.id;
      if(id && id!==ui.panel?.id) await ui.show(id);
    };
    let page=route.page;
    document.addEventListener('whale:presented',e=>{
      const f=features.find(item=>item.id===e.detail.id);
      title.textContent=f.label;
      message.textContent='';
      last.set(f.page,f.id);
      if(page!==f.page) {
        page=f.page;
        whale.navigation.navigate(page).catch(error=>showError(error.code));
      }
    });
    document.addEventListener('whale:featureerror',e=>showError(e.detail.code));
    whale.events.on('navigation.changed',next=>{
      page=next.page;
      showPage(page).catch(error=>showError(error.code));
    });
    await showPage(page);
  } catch (error) {
    showError(error.code||'SDK 1.1');
  }
})();
