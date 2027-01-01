'use strict';
{
  const {numeric, toggle} = window.WhaleFields;
  const layouts = {
    'voice.delivery':[toggle('enabled','启用语音'),toggle('privateChats','私聊'),toggle('groups','群聊'),
      numeric('probability','自动发送概率',0,100,'%',.1),numeric('timeout','合成超时',5,90,'秒',.1)],
  };

  function load({sdk, get}) {
    get('voice',()=>sdk.voice.getSettings());
  }

  function renderPage(ctx) {
    const {id, state, body, data, sdk, editor, indicators} = ctx;
    if(data.voice && data.voice.supported!==false){
      if(id==='voice.delivery'){
        const specs=layouts[id].slice();
        if(data.voice.provider==='volcengine')specs.push(numeric('speed','语速倍率',.5,2,'',.05));
        editor(state,body,specs,data.voice,patch=>sdk.voice.update(patch));
      } else indicators(body,data.voice,[['provider','当前服务'],['model','语音模型'],['voice','已选音色']]);
    }
  }

  window.WhalePages.voice = {
    sections: {
      'voice.delivery': {formTitle: '语音发送'},
      'voice.devices': {
        description: '在设备选择器中检查输出设备、测试语音和管理驱动。',
        overview: [['devices','可选设备'],['testing','设备测试','测试中','未在测试'],['hasDeviceError','设备状态','需要检查','未发现异常']],
        actions: ['test','cancelTest','driver']
      },
      'voice.model': {
        overview: [['providers','服务商']],
        actions: ['models','voices','checkKey'],
        shortcuts: ['voice-choices'],
        primary: ['preview','试听']
      }
    },
    load,
    render: renderPage
  };
}
