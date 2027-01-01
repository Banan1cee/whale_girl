'use strict';
{
  const {numeric, toggle} = window.WhaleFields;
  const layouts = {
    'moments.publish':[toggle('featureEnabled','允许发表'),toggle('enabled','定时发表'),toggle('withImage','按情绪配图'),
      numeric('interval','发表间隔',.5,168,'小时',.1),numeric('maxPerDay','每日上限',0,100,'条')],
  };

  function load({id, sdk, get}) {
    if(id==='moments.publish')get('publish',()=>sdk.moments.getSettings());
    if(id==='moments.cache'||id==='moments.interact')get('feed',()=>sdk.moments.list({limit:50}));
  }

  function renderPage(ctx) {
    const {id, state, body, data, sdk, el, section, editor, muted} = ctx;
    if(data.publish)editor(state,body,layouts[id],data.publish,patch=>sdk.moments.update(patch));
    if(data.feed){
      const stream=el('div','sheet-stream');
      for(const post of data.feed){
        stream.append(el('article','stream-row',el('div','line-copy',el('strong','',post.author||'未署名'),
          el('small','',post.time),el('p','',post.text||'图片动态'))));
      }
      if(!data.feed.length)stream.append(muted('还没有读取到动态。可以在本地缓存中刷新。'));
      section(body,'最近动态',stream);
    }
  }

  window.WhalePages.moments = {
    sections: {
      'moments.publish': {
        formTitle: '发表计划',
        actions: ['publish','imagesHappy','imagesCute','imagesAngry']
      },
      'moments.proactive': {
        formTitle: '主动评论',
        actions: ['targets','preview'],
        extra: true
      },
      'moments.cache': {
        formTitle: '自动读取',
        actions: ['read'],
        extra: true
      },
      'moments.assistant': {
        description: '查看待处理的评论，核对回复后再发送。联系人与回复内容由鲸鲸保护。',
        overview: [['pending','待处理'],['contacts','白名单']],
        actions: ['loadComments','pickContacts','reviewReply','check']
      },
      'moments.interact': {
        description: '从最近的动态中选择一条，在鲸鲸中确认互动对象与内容。',
        overview: [['posts','缓存动态']],
        actions: ['interact','copy']
      }
    },
    load,
    render: renderPage
  };
}
