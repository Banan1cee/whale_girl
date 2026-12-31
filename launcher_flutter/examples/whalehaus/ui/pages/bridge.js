'use strict';
{
  function load({id, sdk, get}) {
    if(id==='bridge.accounts') get('connection',()=>sdk.bridge.getStatus());
  }

  function renderPage(ctx) {
    const {data, body, indicators} = ctx;
    if(!data.connection) return;
    indicators(body,data.connection,[
      ['connected','微信桥接','已连接','未连接'],
      ['wechatConnected','微信','在线','未检测到登录'],
      ['uiaReady','界面自动化','可用','等待检测'],
      ['listenerReady','消息监听','监听中','尚未监听']
    ]);
  }

  window.WhalePages.bridge = {
    sections: {
      'bridge.compatibility': {
        formTitle: '接收与回应',
        actions: ['bind','data'],
        extra: true
      },
      'bridge.delivery': {
        formTitle: '后台输入',
        extra: true
      },
      'bridge.scope': {
        description: '按联系人和群聊选择允许鲸鲸回复的范围。',
        overview: [['whitelistOnly','回复范围','仅白名单','不限于白名单']],
        primary: ['contacts','选择联系人']
      },
      'bridge.console': {
        description: '控制台日志仅在鲸鲸窗口内查看，主题不会获取聊天内容。',
        overview: [['logs','日志条目'],['paused','日志滚动','已暂停','自动滚动']],
        actions: ['pause','copy','logFile','clear'],
        shortcuts: ['restart-bridge']
      },
      'bridge.accounts': {
        overview: [['accounts','发现的账号'],['switching','账号状态','正在切换','未在切换']],
        actions: ['bind','switchAccount','restart'],
        editor: '查看账号连接详情'
      }
    },
    load,
    render: renderPage
  };
}
