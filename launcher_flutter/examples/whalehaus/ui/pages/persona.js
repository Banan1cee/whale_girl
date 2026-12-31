'use strict';
{
  const {field, numeric, prose} = window.WhaleFields;
  const layouts = {
    'persona.profile':[field('name','名字','text',{maxLength:80}),numeric('age','年龄',0,150,'岁'),
      field('job','职业','text',{maxLength:200,wide:true}),prose('personality','性格',4000,6)],
    'persona.appearance':[prose('appearance','外观',4000),prose('background','经历',12000,7)],
    'persona.expression':[numeric('privateMaxChars','私聊字数上限',40,4000,'字'),numeric('groupMaxChars','群聊字数上限',20,4000,'字'),
      numeric('maxBubbles','最多拆分',1,8,'条'),numeric('emojiChance','颜文字概率',0,1,'',.01),
      prose('customPrompt','自定义补充',24000,6)],
    'persona.memory':[numeric('historyTurns','私聊历史',4,400,'条'),numeric('groupHistoryTurns','群聊历史',2,300,'条')],
  };

  function load({id, sdk, get}) {
    if((layouts[id]||id==='persona.presets'))get('persona',()=>sdk.persona.get());
    if(id==='persona.presets')get('presets',()=>sdk.persona.presets.list());
  }

  function renderPage(ctx) {
    const {id, state, body, data, sdk, el, section, editor, controls, listOf, muted, labelButton, open} = ctx;
    if(id==='persona.presets'){
      const rows=Array.isArray(data.presets)?data.presets:listOf(data.presets?.presets);
      const current=rows.find(item=>item.id===data.persona?.sourcePreset);
      const caption=data.persona?.name || current?.name || (data.persona?'手写人设':'当前人设');
      const name=el('div','line-copy',el('small','','当前使用'),el('strong','',caption));
      const portrait=el('img','preset-portrait');
      portrait.src='jingjing.png';portrait.alt='';
      const active=el('div','active-persona',portrait,name,
        labelButton('编辑人设','edit',()=>open('persona.profile')));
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
  }

  window.WhalePages.persona = {
    sections: {
      'persona.profile': {formTitle: '基本资料'},
      'persona.appearance': {formTitle: '形象与故事'},
      'persona.expression': {formTitle: '回复习惯'},
      'persona.memory': {
        formTitle: '对话上下文',
        overview: [['conversations','会话']],
        actions: ['clearMemory'],
        primary: ['memoryChats','读取会话']
      },
      'persona.owners': {
        description: '主人身份只在鲸鲸的账号选择器中显示。可以添加多位主人，或修改已绑定的账号。',
        overview: [['owners','主人账号']],
        actions: ['editOwner','removeOwner'],
        primary: ['addOwner','添加主人']
      },
      'persona.knowledge': {
        description: '全局知识适用于所有人。个人和群聊知识只在对应会话生效。',
        overview: [['knowledge','知识条目']],
        actions: ['import','saveKnowledge','editKnowledge','deleteKnowledge']
      },
      'persona.presets': {
        overview: [['presets','预设']],
        actions: ['editTitle','create','export','exportPrompt'],
        shortcuts: ['create-preset','presets'],
        editor: '管理预设和版本'
      }
    },
    load,
    render: renderPage
  };
}
