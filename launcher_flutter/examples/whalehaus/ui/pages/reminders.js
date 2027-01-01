'use strict';
{
  const {numeric, toggle} = window.WhaleFields;
  const layouts = {
    'reminders.rules':[toggle('enabled','开启提醒'),numeric('maxPerDay','每天上限',0,200,'次'),
      numeric('quietAfterMinutes','刚聊过时跳过',0,1440,'分钟')],
  };

  function load({id, sdk, get}) {
    if(id==='reminders.rules')get('rules',()=>sdk.reminders.getSettings());
    if(id==='reminders.list')get('reminders',()=>sdk.reminders.list({limit:100}));
  }

  function renderPage(ctx) {
    const {id, state, body, data, sdk, el, section, editor, muted, act, controls} = ctx;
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
  }

  window.WhalePages.reminders = {
    sections: {
      'reminders.rules': {formTitle: '提醒频率'},
      'reminders.diary': {
        formTitle: '每日记录',
        actions: ['generate','folder'],
        extra: true
      },
      'reminders.care': {
        formTitle: '主动关心',
        extra: true
      },
      'reminders.group': {
        formTitle: '群聊冷场',
        primary: ['pickGroups','选择群聊'],
        extra: true
      },
      'reminders.list': {shortcuts: ['new-reminder']}
    },
    load,
    render: renderPage
  };
}
