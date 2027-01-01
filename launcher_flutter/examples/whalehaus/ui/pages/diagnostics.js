'use strict';
{
  function load({id, sdk, get}) {
    if(id==='diagnostics.checks')get('diagnostics',()=>sdk.diagnostics.summary());
  }

  function renderPage(ctx) {
    const {id, body, indicators, app} = ctx;
    if(id==='diagnostics.checks')window.WhaleRuntime.mount(ctx);
    if(id==='diagnostics.environment') {
      indicators(body,app,[['version','启动器版本'],['platform','运行平台'],['sdkVersion','主题 SDK']]);
    }
  }

  window.WhalePages.diagnostics = {
    sections: {
      'diagnostics.logs': {
        description: '在鲸鲸中查看运行日志、筛选错误或导出诊断信息。',
        overview: [['logs','日志条目'],['onlyErrors','日志筛选','仅显示错误','全部日志']],
        actions: ['copy','clear'],
        primary: ['export','导出日志'],
        editor: '浏览并筛选日志'
      },
      'diagnostics.maintenance': {
        description: '在更改本机配置之前，可以先保存一份备份。',
        actions: ['backup','restore','reset'],
        editor: '查看维护选项'
      },
      'diagnostics.checks': {editor: '查看完整检查结果'},
      'diagnostics.environment': {
        primary: ['data','数据目录'],
        editor: '查看本机运行环境'
      }
    },
    load,
    render: renderPage
  };
}
