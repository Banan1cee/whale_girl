'use strict';
{
  function load({id, sdk, get}) {
    if(id==='status.overview')get('diagnostics',()=>sdk.diagnostics.summary());
  }

  function renderPage(ctx) {
    const {id, body, model, muted} = ctx;
    if(id==='status.overview')return window.WhaleRuntime.mount(ctx);
    const info=model.summary;
    if(id==='status.activity') {
      const count=info.recentCount;
      const summary=Number.isInteger(count)
        ? (count ? '最近有 '+count+' 条活动，打开详情查看内容。' : '本次运行还没有活动记录。')
        : (info.ready ? '打开详情查看最近的消息和处理结果。' : '鲸鲸就绪后，这里会显示最近的活动。');
      body.append(muted(summary));
    }
    if(id==='status.usage' && info.promptTokens==null && info.completionTokens==null) {
      body.append(muted('第一次调用模型后会显示输入、输出和缓存命中的词元数。'));
    }
  }

  window.WhalePages.status = {
    sections: {
      'status.host': {
        overview: [['phoneReady','手机控制','已就绪','尚未就绪'],
          ['autoStart','开机启动','已开启','已关闭'],['displayControl','屏幕控制','已开启','已关闭']],
        actions: ['refreshHost','guide','displayOff'],
        editor: '设置主机与远程控制'
      },
      'status.overview': {editor: '查看运行详情'},
      'status.activity': {editor: '查看最近活动'},
      'status.usage': {
        overview: [['promptTokens','输入词元'],['completionTokens','输出词元'],['cacheHitTokens','缓存命中']],
        editor: '查看用量明细'
      }
    },
    load,
    render: renderPage
  };
}
