/* Browser preview only. Load before your theme script, never ship in a theme ZIP. */
(() => {
  if (window.whale) return;
  const listeners = new Map(['runtime.changed', 'settings.changed', 'storage.changed', 'navigation.changed', 'plugins.changed']
    .map(name => [name, new Set()]));
  let status = {running: false, ready: false, bridgeConnected: false,
    wechatConnected: false, uptimeSeconds: 0, busy: false};
  const info = {version: '4.10.0-preview', sdkVersion: '1.1.0', platform: 'windows'};
  const storage = new Map();
  const reminders = [];
  let reminderSequence = 0;
  const previewStickers = [{id: 'preview-happy', category: 'happy', label: '开心', tags: ['开心', '问候']}];
  const previewPlugins = [{id: 'preview-theme', name: '预览主题', version: '1.0.0', kind: 'theme', enabled: false}];
  const invalidBusiness = () => { throw Object.assign(new Error('INVALID_PARAMS'), {code: 'INVALID_PARAMS'}); };
  const listOptions = (options, allowed) => {
    if (!options || typeof options !== 'object' || Array.isArray(options) ||
        Object.keys(options).some(key => !allowed.includes(key))) invalidBusiness();
    const limit = options.limit === undefined ? 100 : options.limit;
    if (!Number.isInteger(limit) || limit < 1 || limit > 100) invalidBusiness();
    return limit;
  };
  const invalidReminder = () => { throw Object.assign(new Error('INVALID_PARAMS'),
    {code: 'INVALID_PARAMS'}); };
  let settings = {theme: 'light', monet: false, textHalo: true,
    backdropOpacity: 0.35, surfaceOpacity: 0.82};
  const request = (method, detail) => {
    window.dispatchEvent(new CustomEvent('whale-preview:operation',
      {detail: {method, ...detail}}));
  };
  let voiceSettings = {supported: true, provider: 'volcengine', model: 'standard', voice: 'preview-voice', enabled: false, privateChats: true, groups: false, probability: 25, timeout: 85, speed: 1};
  let momentsSettings = {featureEnabled: false, enabled: false, withImage: true, interval: 6, maxPerDay: 1};
  let personaContent = {sourcePreset: 'preview-default', name: '鲸鲸', job: '', personality: '', appearance: '', background: '', customPrompt: '', age: 23, privateMaxChars: 100, groupMaxChars: 70, maxBubbles: 2, historyTurns: 200, groupHistoryTurns: 150, emojiChance: 0};
  let presets = [{id:'preview-default',name:'预览预设',source:'builtin'}];
  let presetSequence = 0;
  const copy = value => JSON.parse(JSON.stringify(value));
  const validId = value => typeof value==='string' && value.length>0 && value.length<=256 && !/[\x00-\x1f/\\]/.test(value);
  const validName = value => typeof value==='string' && value.trim().length>0 && value.length<=40 && !/[\x00-\x1f]/.test(value);
  const fail = code => {throw Object.assign(new Error(code),{code});};
  const voiceProviders = [{id:'volcengine',name:'火山引擎预览',supported:true}];
  const voiceModels = [{id:'standard',name:'标准音色'}];
  const voiceVoices = [{id:'preview-voice',name:'预览音色'}];
  let reminderSettings = {enabled: false, maxPerDay: 0, quietAfterMinutes: 30};
  const validatePatch = (patch, fields) => {
    if (!patch || typeof patch !== 'object' || Array.isArray(patch) || !Object.keys(patch).length) invalidBusiness();
    for (const [key, value] of Object.entries(patch)) {
      const rule = fields[key];
      if (!rule || !rule(value)) invalidBusiness();
    }
  };
  const bool = value => typeof value === 'boolean';
  const number = (min, max, integer = false) => value => typeof value === 'number' && Number.isFinite(value) && value >= min && value <= max && (!integer || Number.isInteger(value));
  const voiceFields = {provider:value=>voiceProviders.some(row=>row.id===value),model:value=>voiceModels.some(row=>row.id===value),voice:value=>voiceVoices.some(row=>row.id===value),enabled: bool, privateChats: bool, groups: bool, probability: number(0, 100), timeout: number(5, 90), speed: number(.5, 2)};
  const momentsFields = {enabled: bool, featureEnabled: bool, withImage: bool, interval: number(.5, 168), maxPerDay: number(0, 100, true)};
  const personaFields = {};
  for (const [key, limit] of Object.entries({name:80,job:200,personality:4000,appearance:4000,background:12000,customPrompt:24000})) personaFields[key] = value => typeof value === 'string' && value.length <= limit;
  for (const [key, min, max] of [['age',0,150],['privateMaxChars',40,4000],['groupMaxChars',20,4000],['maxBubbles',1,8],['historyTurns',4,400],['groupHistoryTurns',2,300],['emojiChance',0,1]]) personaFields[key] = number(min,max,key !== 'emojiChance');
  const pages = new Set(['status', 'persona', 'stickers', 'voice', 'moments',
    'reminders', 'bridge', 'diagnostics', 'plugins', 'themes', 'settings']);
  let currentPage = 'status';
  const snapshot = () => Object.freeze({...status});
  const on = (event, listener) => {
    if (!listeners.has(event) || typeof listener !== 'function') {
      throw Object.assign(new Error('INVALID_EVENT'), {code: 'INVALID_EVENT'});
    }
    listeners.get(event).add(listener);
    return () => listeners.get(event).delete(listener);
  };
  const emit = (event, detail) => {
    for (const listener of [...listeners.get(event)]) {
      try { listener(Object.freeze({...detail})); } catch (_) { /* Isolate listeners. */ }
    }
  };
  async function readText(path) {
    const files = window.whalePreviewAssets || {};
    if (typeof path !== 'string' || !Object.hasOwn(files, path)) {
      const code = typeof path === 'string' ? 'ASSET_NOT_FOUND' : 'INVALID_PARAMS';
      throw Object.assign(new Error(code), {code});
    }
    return files[path];
  }
  // 和启动器空账号夹具的命令一致，业务数据不会写入离线预览。
  const captions={
    'status.overview':{"refresh":"刷新运行状态"},
    'status.activity':{"refresh":"刷新运行状态"},
    'status.usage':{"refresh":"刷新运行状态"},
    'status.host':{"refresh":"刷新运行状态","refreshHost":"刷新主机状态","displayOff":"关闭当前屏幕","guide":"打开手机控制说明"},
    'persona.presets':{"refresh":"刷新人设","save":"保存人设","export":"打包分享","create":"创建自定义人设","rename":"重命名预设","update":"更新此预设","resetMarket":"恢复作者版本","delete":"删除所选预设","exportPrompt":"仅分享提示词","discard":"撤销未保存的人设修改","editTitle":"编辑人设名称","apply":"应用选中预设"},
    'persona.profile':{"refresh":"刷新人设","save":"保存人设","discard":"撤销未保存的人设修改"},
    'persona.owners':{"refresh":"刷新人设","save":"保存人设","addOwner":"添加主人","discard":"撤销未保存的人设修改","editOwner":"更换主人账号","removeOwner":"删除主人账号"},
    'persona.appearance':{"refresh":"刷新人设","save":"保存人设","discard":"撤销未保存的人设修改"},
    'persona.expression':{"refresh":"刷新人设","save":"保存人设","discard":"撤销未保存的人设修改"},
    'persona.memory':{"refresh":"刷新人设","save":"保存人设","memoryChats":"加载记忆会话","clearMemory":"清空选中会话的内部记忆","discard":"撤销未保存的人设修改"},
    'persona.knowledge':{"loadKnowledge":"刷新知识库","pickTarget":"选择知识所属对象","import":"导入 TXT 或 Markdown","saveKnowledge":"新增知识","cancelEdit":"取消知识编辑","editKnowledge":"编辑知识","deleteKnowledge":"删除知识","changeScope":"选择知识范围"},
    'stickers.gallery':{"refresh":"刷新图库","recent":"最近发图","rescan":"重新扫描","add":"添加图片","directory":"打开表情总目录","createCategory":"新建分类","renameCategory":"重命名当前分类","removeCategory":"删除当前分类","importPresets":"导入预设","match":"本地匹配测试","importMeanings":"导入表情含义","exportMeanings":"导出表情含义","recognize":"识别筛选范围内未标注图片","commonTags":"设置所选图片的共同标签","categories":"返回分类","select":"批量选择","share":"制作分享包","recognizeSelected":"识别所选图片","shareSelected":"分享所选图片","openCategory":"进入图库分类","openFolder":"打开分类目录","editImage":"编辑图片含义","toggleImage":"切换图片启用状态","deleteImage":"删除本地图片","data":"打开数据目录"},
    'stickers.rules':{"refresh":"刷新图库","rescan":"重新扫描","directory":"打开表情总目录","pickDirectory":"选择图库目录","testSend":"向指定会话发送测试图片","save":"保存表情规则","data":"打开数据目录","saveAndRefresh":"应用图库目录"},
    'stickers.packs':{"refresh":"刷新图库","rescan":"重新扫描","directory":"打开表情总目录","importLocal":"导入本地表情包 ZIP","share":"制作分享包","market":"浏览表情包市场","refreshPacks":"刷新已安装表情包","refreshMarket":"刷新表情包市场","previewPack":"预览安装市场表情包","togglePack":"切换表情包启用状态","rebuildPack":"重建表情包向量","uninstallPack":"卸载表情包"},
    'voice.delivery':{"refresh":"刷新语音配置","save":"保存语音配置"},
    'voice.model':{"refresh":"刷新语音配置","models":"获取模型","voices":"获取音色","preview":"试听语音","save":"保存语音配置","checkKey":"测试语音服务密钥","keyPage":"打开当前厂商的密钥页面"},
    'voice.devices':{"refresh":"刷新语音配置","save":"保存语音配置","test":"向文件传输助手发送测试语音","cancelTest":"取消语音测试","driver":"打开官方驱动安装程序"},
    'moments.assistant':{"refresh":"刷新朋友圈设置","pickContacts":"选择回复白名单联系人","loadComments":"刷新评论助手","check":"检查待回复评论","saveParameters":"保存评论助手参数","savePrompt":"保存回复提示词","addContact":"添加输入的白名单联系人","removeContact":"移除白名单联系人","regenerate":"重新生成回复草稿","reviewReply":"编辑回复并确认发送","ignoreComment":"忽略评论"},
    'moments.proactive':{"refresh":"刷新朋友圈设置","targets":"选择主动评论对象","preview":"试写一条评论","saveSchedule":"保存主动评论频率与时段","removeTarget":"移出主动评论目标"},
    'moments.publish':{"refresh":"刷新朋友圈设置","save":"保存发表设置","publish":"真实发表朋友圈","imagesHappy":"打开开心配图目录","imagesCute":"打开可爱配图目录","imagesAngry":"打开生气配图目录"},
    'moments.cache':{"refresh":"刷新朋友圈设置","read":"读取朋友圈缓存"},
    'moments.interact':{"refresh":"刷新朋友圈设置","interact":"在微信朋友圈执行所选互动","copy":"复制文案"},
    'reminders.list':{"refresh":"刷新提醒","cancel":"取消待办提醒"},
    'reminders.rules':{"refresh":"刷新提醒","save":"保存主动与提醒设置"},
    'reminders.diary':{"refresh":"刷新提醒","save":"保存主动与提醒设置","generate":"生成日记","folder":"打开日记文件夹"},
    'reminders.care':{"refresh":"刷新提醒","save":"保存主动与提醒设置"},
    'reminders.group':{"refresh":"刷新提醒","pickGroups":"选择群聊","save":"保存主动与提醒设置"},
    'bridge.accounts':{"refresh":"刷新微信账号","switchAccount":"切换微信账号","restart":"重启微信桥接"},
    'bridge.compatibility':{"refresh":"刷新微信账号","bind":"手动绑定账号","save":"保存兼容设置","data":"打开桥接数据目录"},
    'bridge.delivery':{"refresh":"刷新微信账号","save":"保存兼容设置"},
    'bridge.scope':{"refresh":"刷新微信账号","contacts":"设置发言范围"},
    'bridge.console':{"refresh":"刷新微信账号","pause":"切换日志暂停状态","clear":"清空控制台","copy":"复制当前可见日志","logFile":"打开日志文件"},
    'diagnostics.checks':{"refresh":"检查运行环境","uia":"UIA 自检","loopback":"本次改用本机端口重试"},
    'diagnostics.logs':{"refresh":"检查运行环境","export":"导出日志","clear":"清空日志视图","copy":"复制可见日志"},
    'diagnostics.environment':{"refresh":"检查运行环境","data":"打开数据目录"},
    'diagnostics.maintenance':{"refresh":"检查运行环境","backup":"备份记忆","restore":"恢复记忆","reset":"重置全部数据"},
    'plugins.overview':{"refresh":"刷新市场","install":"从本地安装","toggle":"启用插件、人设与主题","terms":"查看插件免责声明","discover":"浏览市场","installed":"查看已安装的包","details":"浏览市场详情","manage":"管理已安装的包","settings":"编辑插件设置","toggleItem":"切换单个包的启用状态","uninstall":"卸载指定的包","installFromMarket":"安装或更新市场包","favorite":"切换收藏状态","discuss":"打开评论页","rollback":"恢复上一版主题","document":"查看市场文档","clearSearch":"清除市场搜索"},
    'plugins.plugins':{"refresh":"刷新市场","install":"从本地安装","toggle":"启用插件、人设与主题","terms":"查看插件免责声明","discover":"浏览市场","installed":"查看已安装的包","details":"浏览市场详情","manage":"管理已安装的包","settings":"编辑插件设置","toggleItem":"切换单个包的启用状态","uninstall":"卸载指定的包","installFromMarket":"安装或更新市场包","favorite":"切换收藏状态","discuss":"打开评论页","document":"查看市场文档","clearSearch":"清除市场搜索"},
    'plugins.personas':{"refresh":"刷新市场","install":"从本地安装","toggle":"启用插件、人设与主题","terms":"查看插件免责声明","discover":"浏览市场","installed":"查看已安装的包","details":"浏览市场详情","managePersona":"安装或卸载人设","document":"查看市场文档","clearSearch":"清除市场搜索"},
    'plugins.stickers':{"refresh":"刷新市场","install":"从本地安装","terms":"查看插件免责声明","discover":"浏览市场","installed":"查看已安装的包","details":"浏览市场详情","manage":"管理已安装的包","toggleItem":"切换单个包的启用状态","rebuild":"重建表情包向量","uninstall":"卸载指定的包","document":"查看市场文档","clearSearch":"清除市场搜索"},
    'plugins.themes':{"refresh":"刷新市场","install":"从本地安装","terms":"查看插件免责声明","discover":"浏览市场","installed":"查看已安装的包","details":"浏览市场详情","manage":"管理已安装的包","uninstall":"卸载指定的包","installFromMarket":"安装或更新市场包","favorite":"切换收藏状态","discuss":"打开评论页","rollback":"恢复上一版主题","document":"查看市场文档","clearSearch":"清除市场搜索"},
    'themes.installed':{"refresh":"刷新主题","apply":"切换主题","restore":"恢复内置外观","startup":"切换启动动画"},
    'themes.builtin':{"refresh":"刷新主题","restore":"恢复内置外观","backdrop":"选择背景图片","clearBackdrop":"清除背景","save":"保存内置外观"},
    'settings.api.chat':{"refresh":"刷新设置","test":"测试连接","save":"保存当前分组","defaults":"恢复当前组默认值"},
    'settings.api.vision':{"refresh":"刷新设置","test":"测试连接","save":"保存当前分组","copyChat":"从聊天复制接口"},
    'settings.api.voice':{"refresh":"刷新设置","test":"测试连接","save":"保存当前分组"},
    'settings.api.search':{"refresh":"刷新设置","test":"测试连接","save":"保存当前分组"},
    'settings.admin':{"refresh":"刷新设置","save":"保存当前分组","clearAdmin":"清除管理员魔咒"},
    'settings.advanced.group':{"refresh":"刷新设置","save":"保存当前分组","defaults":"恢复当前组默认值"},
    'settings.advanced.wechat':{"refresh":"刷新设置","save":"保存当前分组","defaults":"恢复当前组默认值"},
    'settings.advanced.web-links':{"refresh":"刷新设置","save":"保存当前分组","defaults":"恢复当前组默认值"},
    'settings.advanced.conversation':{"refresh":"刷新设置","save":"保存当前分组","defaults":"恢复当前组默认值"},
    'settings.advanced.runtime':{"refresh":"刷新设置","importMemory":"检查旧版记忆","save":"保存当前分组","defaults":"恢复当前组默认值"},
    'settings.system':{"update":"检查更新","notices":"查看公告","tutorial":"打开官网与教程","sponsor":"打开赞助页"},
  };
  const schema = window.whalePreviewCatalog;
  const allowed = permission => !!schema && (window.whalePreviewPermissions||[]).includes(permission);
  const embed = allowed('features.embed');
  const fieldValues = new Map();
  const areas = new Map();
  let current = null;
  function renderArea(p, isBar) {
    const old=areas.get(isBar);
    const from=old?.getBoundingClientRect();
    old?.remove();
    areas.delete(isBar);
    if (!isBar) current=p?.visible && !p.staged && !p.frozen?p.id:null;
    if (p?.staged) return;
    if (!p?.visible) return;
    const item = schema.features.find(feature=>feature.id===p.id);
    if (!isBar && !item) invalidBusiness();
    const area=document.createElement('section');
    area.dataset.whalePreview=isBar?'toolbar':p.id;
    areas.set(isBar, area);
    Object.assign(area.style,{
      position:'fixed', zIndex:'1000', boxSizing:'border-box', overflow:'auto',
      top:p.y*100+'vh', left:p.x*100+'vw', width:p.width*100+'vw', height:p.height*100+'vh',
      border:'1px dashed #7892ab88', borderRadius:'14px', color:p.dark?'#eaf1ff':'#15345a',
      background:p.dark?'#172239ea':'#f4f8ffeb', font:'14px/1.6 system-ui,sans-serif',
      padding:isBar?'0 8px':'20px', textAlign:isBar?'center':'left'
    });
    if (isBar) {
      area.style.display='grid';
      area.style.placeContent='center';
      area.textContent='预览 · 启动器工具栏';
    } else {
      const title=document.createElement('strong');
      title.style.fontSize='20px';
      title.textContent=item.label+' · 浏览器预览';
      area.append(title);
      const intro=document.createElement('p');
      intro.textContent='此区域在配套启动器中显示真实控件。预览不会读取或更改鲸鲸数据。';
      area.append(intro);
      const details=document.createElement('code');
      details.textContent=item.id+'  '+item.actions.join(' · ');
      area.append(details);
      for (const field of schema.fields.filter(f=>f.feature===p.id)) {
        const row=document.createElement('div');
        Object.assign(row.style,{padding:'12px',margin:'6px 0',borderBottom:'1px solid #7698b944'});
        if(field.path===p.field)row.style.outline='2px solid '+(p.accent||'#2469ea');
        row.textContent=field.label+'     '+field.path;
        area.append(row);
      }
    }
    const overlay=document.querySelector('dialog[open]');
    (overlay||document.body).append(area);
    area.inert=!!p.frozen;
    if (!isBar && !p.still && !p.frozen && p.motion?.ms && area.animate) {
      const {ms,frames,reflow}=p.motion;
      const to=area.getBoundingClientRect();
      if (old?.dataset.whalePreview!==p.id) {
        area.animate(frames.map(([x,y,s,opacity])=>({
          transform:'translate('+x*100+'%,'+y*100+'%) scale('+s+')',opacity
        })),ms);
      } else if (reflow && to.width && to.height) {
        area.animate(reflow.map(t=>({
          transformOrigin:'0 0',
          transform:'translate('+(from.left-to.left)*(1-t)+'px,'+(from.top-to.top)*(1-t)+'px) scale('+
            (1+(from.width/to.width-1)*(1-t))+','+(1+(from.height/to.height-1)*(1-t))+')'
        })),ms);
      }
    }
    overlay?.addEventListener('close',()=>{
      if(areas.get(isBar)===area && !area.isConnected)document.body.append(area);
    },{once:true});
    area.querySelector('[style*="outline"]')?.scrollIntoView({block:'nearest'});
  }
  async function callFeature(method,params={}) {
    if (!embed) fail('PERMISSION_DENIED');
    if (method==='features.profile') {
      await new Promise(resolve=>setTimeout(resolve,params.ms));
      return {mock:true,windowMs:params.ms,frames:0,buildP95Ms:0,rasterP95Ms:0,totalP95Ms:0};
    }
    if(method==='features.fields'||method==='features.update'){
      const id=params.id, group=schema.pageFields?.[id];
      if(!group)fail('INVALID_PARAMS');
      if(id.split('.')[0]!==currentPage)fail('FEATURE_INACTIVE');
      if(!allowed('settings.fields.read')||!allowed(schema.models[id].permission))fail('PERMISSION_DENIED');
      if(method==='features.fields')return copy(group.fields.map(f=>({...f,value:fieldValues.get(f.path)??f.value})));
      if(!allowed('features.invoke')||!allowed('settings.fields.write')||!allowed(group.write))fail('PERMISSION_DENIED');
      const entries=Object.entries(params.patch||{});
      if(!entries.length)fail('INVALID_PARAMS');
      for (const [key,value] of entries) {
        const f=group.fields.find(item=>item.path===key);
        if(!f || (f.kind==='bool'?typeof value!=='boolean':
          f.kind==='time'? typeof value!=='string'||value.length!==5||!/^(?:[01]\d|2[0-3]):[0-5]\d$/.test(value):
          f.options?!f.options.some(o=>o.value===value):!Number.isFinite(value)||
            value<f.min||value>f.max||(f.step===1&&!Number.isInteger(value)))) fail('INVALID_PARAMS');
      }
      for (const [key,value] of entries)fieldValues.set(key,value);
      if (params.patch['sticker.mode']&&params.patch['sticker.mode']!=='smart')fieldValues.set('sticker.fallback',false);
      request(method,params);
      return null;
    }
    if (method==='features.describe'||method==='features.execute') {
      const descriptor=schema.features.find(f=>f.id===params.id);
      if(!descriptor)fail('INVALID_PARAMS');
      if(descriptor.page!==currentPage)fail('FEATURE_INACTIVE');
      if(current)fail('FEATURE_BUSY');
      const access=schema.models?.[descriptor.id];
      const canRead=access && allowed(access.permission);
      if(method==='features.execute'){
        if(!allowed('features.invoke'))fail('PERMISSION_DENIED');
        if(!access?.requests.includes(params.action))fail('INVALID_PARAMS');
        request(method,params);
        return null;
      }
      const market=canRead && (descriptor.page==='plugins'||descriptor.id==='themes.installed');
      return {id:descriptor.id,loading:false,
        summary:market?{accepted:true,enabled:true}:{},
        items:market?(descriptor.id==='themes.installed'?[
          {id:'default:startup',name:'鲸鲸默认动画',builtIn:true,startup:true,selected:true},
          {id:'bundled',name:'当前内置主题',builtIn:true,selected:true}
        ]:previewPlugins.filter(p=>descriptor.id==='plugins.overview'||descriptor.id==='plugins.themes'&&p.kind==='theme')
          .map(p=>({...p,theme:p.kind==='theme',installed:true,builtIn:false,selected:p.enabled}))):[],
        actions:descriptor.actions.map(action=>({action,label:captions[descriptor.id]?.[action]||action,enabled:true,
          editor:!access?.requests.includes(action)}))};
    }
    if (method==='features.list') return copy(schema.features);
    if (method==='settings.fields') return copy(schema.fields);
    if (method==='features.dismiss'||method==='features.resetToolbar') {
      renderArea(null,method==='features.resetToolbar'); return null;
    }
    if (method==='features.present'||method==='features.toolbar') {
      renderArea(params,method==='features.toolbar'); return null;
    }
    if (!current||params.id!==current) fail('FEATURE_INACTIVE');
    const list=schema.features.find(f=>f.id===current).actions;
    if (method==='features.actions') return list.map(action=>({action,label:captions[current]?.[action]||action,enabled:true}));
    if (method==='features.invoke') {
      if (!allowed('features.invoke')) fail('PERMISSION_DENIED');
      if (!list.includes(params.action)) invalidBusiness();
      request(method,params);return null;
    }
    fail('METHOD_NOT_ALLOWED');
  }
  const shared=window.whaleFeatureFactory?.(callFeature);
  function editableField(key) {
    const field=schema.fields.find(item=>item.path===key && item.direct);
    if (!field) invalidBusiness();
    return field;
  }
  const extraSettings=shared && {
    fields:()=>callFeature('settings.fields'),
    describe:async id=>(await callFeature('settings.fields')).filter(f=>f.feature===id),
    openField: shared.openField,
    readFields:async paths=>{
      if(!allowed('settings.fields.read'))fail('PERMISSION_DENIED');
      if(!Array.isArray(paths)||!paths.length||paths.length>64)invalidBusiness();
      return Object.fromEntries(paths.map(path=>[editableField(path).path,fieldValues.get(path)??null]));
    },
    updateFields:async patch=>{
      if(!allowed('settings.fields.write'))fail('PERMISSION_DENIED');
      if (!patch || !Object.keys(patch).length) invalidBusiness();
      for(const [key,v] of Object.entries(patch)) {
        const f=editableField(key);
        if(f.kind==='bool' ? typeof v!=='boolean' : !Number.isFinite(v)||
           (f.integer&&!Number.isInteger(v))||v<f.min||v>f.max)invalidBusiness();
      }
      request('settings.updateFields',{patch});
      for(const [key,v] of Object.entries(patch))fieldValues.set(key,v);
      return null;
    }
  };
  Object.defineProperty(window, 'whale', {value: Object.freeze({
    features:shared?.featureApi, pages:shared?.featureApi.pages, render:shared?.featureApi.render,
    performance:{getMetrics:shared?.featureApi.profile},
    ready: async () => ({...info}),
    app: Object.freeze({getInfo: async () => ({...info})}),
    runtime: Object.freeze({getStatus: async () => snapshot(),
      start: async () => { request('runtime.start', {}); status = {...status, running: true}; return null; },
      stop: async () => { request('runtime.stop', {}); status = {...status, running: false}; return null; },
      restart: async () => { request('runtime.restart', {}); return null; }}),
    theme: Object.freeze({ready: async () => null,presented: async () => null}),
    assets: Object.freeze({readText, readJson: async path => JSON.parse(await readText(path))}),
    capabilities: Object.freeze({get: async () => ({runtimeRead: true, runtimeEvents: true,
      nativeNavigation: true, runtimeControl: true, storage: true,
      pageModels:embed,featuresEmbed:embed, featuresToolbar:embed, featuresInvoke:embed&&allowed('features.invoke'),
      settingsFields:embed,settingsFieldsRead:allowed('settings.fields.read'),settingsFieldsWrite:allowed('settings.fields.write'),
      themeNavigation: true, navigationEvents: true,
      window: true, personaRead: true, personaWrite: true, settingsRead: true, settingsWrite: true,
      personaPresetsRead:true,personaPresetsWrite:true,momentsContentRead:true,bridgeControl:true,voiceRead: true, voiceWrite: true, momentsRead: true, momentsWrite: true, personaContentRead: true, personaContentWrite: true, bridgeRead: true, reminderSettingsRead: true, reminderSettingsWrite: true,
      stickersRead: true, stickersPreview:allowed('stickers.read')&&allowed('stickers.preview'),stickersWrite: true, diagnosticsRead: true, pluginsRead: true,
      remindersRead: true, remindersWrite: true})}),
    storage: Object.freeze({get: async key => storage.get(key) ?? null,
      set: async (key, value) => { storage.set(key, value);
        emit('storage.changed', {revision: Date.now(), operation: 'set', key}); return null; },
      remove: async key => { storage.delete(key);
        emit('storage.changed', {revision: Date.now(), operation: 'remove', key}); return null; },
      clear: async () => { storage.clear();
        emit('storage.changed', {revision: Date.now(), operation: 'clear'}); return null; }}),
    settings: Object.freeze({...extraSettings,get: async () => ({...settings}),
      update: async patch => {
        request('settings.update', {patch});
        settings = {...settings, ...patch};
        emit('settings.changed', settings);
        return {...settings};
      }}),
    persona: Object.freeze({presets:Object.freeze({list:async()=>copy(presets),
      create:async(name,expectedSourcePreset)=>{
        if(!validName(name)||typeof expectedSourcePreset!=='string'||(expectedSourcePreset&&!validId(expectedSourcePreset)))invalidBusiness();
        if(expectedSourcePreset!==personaContent.sourcePreset)fail('PERSONA_CONFLICT');
        const preset={id:`preview-user-${++presetSequence}`,name:name.trim(),source:'user'};
        request('persona.presets.create',{name,expectedSourcePreset});presets.push(preset);personaContent={...personaContent,sourcePreset:preset.id};return copy(preset);
      },rename:async(id,name)=>{
        if(!validId(id)||!validName(name))invalidBusiness();
        const row=presets.find(item=>item.id===id);if(!row||row.source!=='user')fail('PERSONA_OPERATION_FAILED');
        request('persona.presets.rename',{id,name});row.name=name.trim();return copy(row);
      },delete:async id=>{
        if(!validId(id))invalidBusiness();const row=presets.find(item=>item.id===id);
        if(!row||row.source!=='user')fail('PERSONA_OPERATION_FAILED');
        request('persona.presets.delete',{id});presets=presets.filter(item=>item.id!==id);return null;
      }}),get: async () => ({...personaContent}), update: async (patch, expectedSourcePreset) => {
      validatePatch(patch, personaFields);
      if (expectedSourcePreset !== personaContent.sourcePreset) throw Object.assign(new Error('PERSONA_CONFLICT'), {code:'PERSONA_CONFLICT'});
      request('persona.update', {patch}); personaContent = {...personaContent, ...patch}; return null;
    }, list: async () => presets.map(({id,name})=>({id,name})), select: async id => {if(!validId(id))invalidBusiness();if(!presets.some(row=>row.id===id))fail('INVALID_PARAMS');request('persona.select', {id});personaContent={...personaContent,sourcePreset:id};return null;}}),
    reminders: Object.freeze({getSettings: async () => ({...reminderSettings}), updateSettings: async patch => {
      validatePatch(patch, {enabled:bool,maxPerDay:number(0,100000,true),quietAfterMinutes:number(0,100000,true)});
      request('reminders.updateSettings', {patch}); reminderSettings = {...reminderSettings, ...patch}; return null;
    }, list: async (options = {}) => {
      const {limit = 100} = options;
      if (Object.keys(options).some(key => key !== 'limit') ||
          !Number.isInteger(limit) || limit < 1 || limit > 100) invalidReminder();
      return reminders.slice(0, limit).map(item => ({...item}));
    },
      create: async item => {
        if (!item || typeof item !== 'object' || Array.isArray(item) ||
            Object.keys(item).some(key => !['chatId', 'text', 'dueAt', 'chatType'].includes(key)) ||
            typeof item.chatId !== 'string' || !item.chatId.trim() || item.chatId.length > 120 ||
            /[\x00-\x1f]/.test(item.chatId) || typeof item.text !== 'string' ||
            !item.text.trim() || item.text.length > 200 ||
            !Number.isInteger(item.dueAt) || item.dueAt <= Date.now() || item.dueAt > 8640000000000000 ||
            ('chatType' in item && !['private', 'group'].includes(item.chatType))) invalidReminder();
        request('reminders.create', {item});
        const reminder = {id: `preview-${++reminderSequence}`, chatId: item.chatId,
          text: item.text, dueAt: item.dueAt, status: 'pending'};
        reminders.unshift(reminder);
        return {id: reminder.id, dueAt: reminder.dueAt, status: reminder.status};
      },
      cancel: async id => {
        if (typeof id !== 'string' || !id || id.length > 80 || /[\x00-\x1f]/.test(id)) invalidReminder();
        request('reminders.cancel', {id});
        const index = reminders.findIndex(item => item.id === id);
        if (index < 0) throw Object.assign(new Error('REMINDERS_OPERATION_FAILED'),
          {code: 'REMINDERS_OPERATION_FAILED'});
        reminders.splice(index, 1);
        return null;
      }}),
    voice: Object.freeze({providers:async()=>copy(voiceProviders),models:async provider=>{if(!voiceProviders.some(row=>row.id===provider))invalidBusiness();return copy(voiceModels);},voices:async(provider,model)=>{if(!voiceProviders.some(row=>row.id===provider)||!voiceModels.some(row=>row.id===model))invalidBusiness();return copy(voiceVoices);},getStatus: async () => ({supported:true,enabled:voiceSettings.enabled,provider:voiceSettings.provider,hasError:false}),getSettings: async () => ({...voiceSettings}),update: async patch => {validatePatch(patch,voiceFields);request('voice.update',{patch}); voiceSettings={...voiceSettings,...patch};return {...voiceSettings};}}),
    moments: Object.freeze({list:async(options={})=>{listOptions(options,['limit']);return [];},getSettings: async () => ({...momentsSettings}),update: async patch => {validatePatch(patch,momentsFields);if(patch.enabled === true && patch.featureEnabled !== true) invalidBusiness();request('moments.update',{patch}); momentsSettings={...momentsSettings,...patch};return {...momentsSettings};}}),
    bridge: Object.freeze({restart:async()=>{request('bridge.restart',{});return null;},getStatus: async () => ({connected:status.bridgeConnected,wechatConnected:status.wechatConnected,uiaReady:false,listenerReady:false,lastSeenSeconds:-1,accountIssue:false})}),
    stickers: Object.freeze({getStatus: async () => ({enabled: true, total: previewStickers.length,
      categories: [{id: 'happy', label: '开心', count: previewStickers.length}]}),
      thumbnails:async ids=>{
        if(!allowed('stickers.read')||!allowed('stickers.preview'))fail('PERMISSION_DENIED');
        if(!Array.isArray(ids)||!ids.length||ids.length>8||ids.some(x=>typeof x!=='string'||!x)||new Set(ids).size!==ids.length)fail('INVALID_PARAMS');
        return {};
      },
      list: async (options = {}) => {
        const limit = listOptions(options, ['limit', 'category']);
        if ('category' in options && (typeof options.category !== 'string' || !options.category ||
            options.category.length > 120 || /[\x00-\x1f\\/]/.test(options.category) ||
            ['.', '..'].includes(options.category) ||
            (options.category.includes(':') && !options.category.startsWith('x:') && !options.category.startsWith('pack:')))) invalidBusiness();
        return previewStickers.filter(item => !options.category || item.category === options.category)
          .slice(0, limit).map(item => ({...item, tags: [...item.tags]}));
      }, rescan: async () => { request('stickers.rescan', {}); return null; }}),
    diagnostics: Object.freeze({summary: async () => ({running: status.running, ready: status.ready,
      bridgeConnected: status.bridgeConnected, wechatConnected: status.wechatConnected,
      uptimeSeconds: Math.min(Number.MAX_SAFE_INTEGER, Math.max(0, Math.trunc(status.uptimeSeconds))), hasError: false,
      counters: {received: 0, replied: 0, sent: 0, failed: 0},
      bridge: {uiaReady: false, listenerReady: false, lastSeenSeconds: -1}})}),
    plugins: Object.freeze({list: async (options = {}) => {
      const limit = listOptions(options, ['limit']);
      return previewPlugins.slice(0, limit).map(item => ({...item}));
    }}),
    window: Object.freeze({minimize: async () => { request('window.minimize', {}); return null; },
      maximize: async () => { request('window.maximize', {}); return null; },
      restore: async () => { request('window.restore', {}); return null; }}),
    events: Object.freeze({on, off: (name, listener) => {
      if (listeners.has(name)) listeners.get(name).delete(listener);
    }}),
    navigation: Object.freeze({getCurrent: async () => Object.freeze({page: currentPage}),
      navigate: async page => {
        if (!pages.has(page)) throw Object.assign(new Error('INVALID_PARAMS'), {code: 'INVALID_PARAMS'});
        if (page !== currentPage) {
          currentPage = page;
          emit('navigation.changed', {page});
        }
        request('navigation.navigate', {page});
        return null;
      }, openNative: async page => {
      if (!pages.has(page)) throw Object.assign(new Error('INVALID_PARAMS'), {code: 'INVALID_PARAMS'});
      if (page !== currentPage) {
        currentPage = page;
        emit('navigation.changed', {page});
      }
      window.dispatchEvent(new CustomEvent('whale-preview:navigate', {detail: {page}}));
      return null;
    }}),
  }), writable: false, configurable: false});
  window.whalePreview = Object.freeze({setRuntime(next) {
    for (const key of Object.keys(next)) {
      if (!(key in status) || typeof next[key] !== typeof status[key]) throw new Error('Invalid mock status');
    }
    status = {...status, ...next};
    emit('runtime.changed', snapshot());
  }, onOperation(listener) {
    window.addEventListener('whale-preview:operation', listener);
    return () => window.removeEventListener('whale-preview:operation', listener);
  }});
})();
