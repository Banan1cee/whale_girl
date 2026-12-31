'use strict';
{
  function load({id, get, sdk, fields, data}) {
    const schema=fields.filter(f=>f.feature===id);
    data.direct=schema.filter(f=>f.direct);
    data.secure=schema.filter(f=>!f.direct);
    if(data.direct.length)get('settings',()=>sdk.settings.readFields(data.direct.map(f=>f.path)));
  }

  function renderPage(ctx) {
    const {id, state, body, data, sdk, app, el, editor, section, labelButton} = ctx;
    if(id==='settings.system')body.prepend(el('p','version-label','鲸鲸  '+app.version));
    if(data.settings)editor(state,body,data.direct,data.settings,patch=>sdk.settings.updateFields(patch));
    if(data.secure?.length){
      const group=el('div','protected-list');
      for(const descriptor of data.secure){
        const link=labelButton(descriptor.label,'right',()=>state.trusted(null,descriptor.path));
        link.dataset.field=descriptor.path;
        if(descriptor.hint)link.title=descriptor.hint;
        group.append(link);
      }
      section(body,'在鲸鲸中编辑',group);
    }
  }

  window.WhalePages.settings = {
    sections: {
      'settings.admin': {
        description: '请在鲸鲸的安全输入框中设置管理员口令。主题不会读取口令。',
        actions: ['clearAdmin']
      },
      'settings.system': {
        description: '查看当前版本、检查更新或打开使用教程。',
        actions: ['update','notices','tutorial','sponsor'],
        shortcuts: ['base']
      },
      'settings.advanced.runtime': {primary: ['importMemory','转换旧版记忆']},
      'settings.api.chat': {shortcuts: ['sampling']},
      'settings.advanced.group': {shortcuts: ['pacing']}
    },
    load,
    render: renderPage
  };
}
