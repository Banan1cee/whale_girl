'use strict';
(() => {
  const sdk = window.whale;
  const $ = (selector, scope = document) => scope.querySelector(selector);
  const $$ = (selector, scope = document) => Array.from(scope.querySelectorAll(selector));
  const root = document.documentElement;
  const reduced = matchMedia('(prefers-reduced-motion: reduce)');
  const mobile = matchMedia('(max-width: 680px)');
  const mini = matchMedia('(min-width: 681px) and (max-width: 1020px)');
  const pages = {
    status: ['工作台', 'gzt zt 首页 运行状态 概览 连接 消息统计 home dashboard'],
    persona: ['人设管理', 'rs rsgl 预设 提示词 角色 知识库 记忆 上下文'],
    stickers: ['表情包', 'bq bqb 贴纸 图库 资源包 情绪 分类'],
    voice: ['语音', 'yy 配音 语音合成 音色 tts'],
    moments: ['朋友圈', 'pyq 动态 发布 评论 点赞'],
    reminders: ['提醒', 'tx 日记 定时 关怀 免打扰 主动'],
    bridge: ['微信连接', 'wx wxlj qj 桥接 兼容 账号 登录'],
    diagnostics: ['运行诊断', 'yxzd zd 日志 计数 消息统计 故障 状态'],
    plugins: ['插件管理', 'cj cjgl 插件市场 安装 扩展'],
    themes: ['外观与主题', 'wg zt 皮肤 深色 夜间 动画 玻璃 快捷入口'],
    settings: ['设置', 'sz api 模型 密钥 系统 配置']
  };
  const keys = Object.keys(pages);
  const stats = { received: '收到', replied: '已回复', sent: '已发送', failed: '失败' };
  const defaultLinks = ['@edit-persona', '@voice-choices', '@new-reminder', 'plugins'];
  const prefs = {night: false, still: false, solid: false, compact: false, glassStyle: 0, dialogLayout: 0, dialogCustom: {}, links: defaultLinks};
  let active = false, page = 'status', capabilities = {}, app = {}, runtime = {};
  let timeAt = 0, lastStats, nextPoll, requestId = 0, prevCommand = 0, runtimeVersion = 0;
  let controls, backdrop, searchMode = 'pages';
  let selection = [], chosen = 0, matches = [], toastId, ticker, styler;
  const unsub = [], revisions = {}, events = new AbortController();
  const listen = (target, name, handler) => target.addEventListener(name, handler, {signal:events.signal});
  const known = key => Object.hasOwn(pages, key);
  const smooth = () => !prefs.still && !reduced.matches;
  const label = key => pages[key][0];
  const decimals = new Intl.NumberFormat('zh-CN', {maximumFractionDigits: 2});
  const num = n => Number.isFinite(n) && n >= 0 ? decimals.format(n) : '—';
  const unit = (n, suffix) => Number.isFinite(n) && n >= 0 ? num(n) + suffix : '—';
  const limit = (n, suffix) => n === 0 ? '不限' : unit(n,suffix);
  const toggleText = enabled => enabled === true ? '已开启' : enabled === false ? '已关闭' : '—';
  const pad = n => String(n).padStart(2, '0');
  const stamp = date => [date.getHours(), date.getMinutes(), date.getSeconds()].map(pad).join(':');
  const now = () => performance.now();

  // 业务数据只进入文本节点，避免把预设名或标签解释成页面结构。
  function el(tag, className, ...children) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    for (const value of children) if (value != null) node.append(value);
    return node;
  }
  function icon(name) {
    const ns = 'http://www.w3.org/2000/svg';
    const svg = document.createElementNS(ns, 'svg');
    const use = document.createElementNS(ns, 'use');
    use.setAttribute('href', '#i-' + name);
    svg.setAttribute('class', 'ic');
    svg.setAttribute('aria-hidden', 'true');
    svg.append(use);
    return svg;
  }
  function button(cls, text, action, value) {
    const item = el('button', cls, text);
    item.type = 'button';
    if (action) item.dataset[action] = value;
    return item;
  }
  function setLabel(btn, text) {
    btn.title = text;
    btn.setAttribute('aria-label', text);
  }
  function toast(message) {
    const node = $('#toast');
    node.textContent = message;
    node.hidden = false;
    clearTimeout(toastId);
    toastId = setTimeout(() => { node.hidden = true; }, 3500);
  }
  function hint(error, fallback) {
    return ({
      THEME_INACTIVE: '主题尚未激活，请稍后重试。',
      PERMISSION_DENIED: '该主题没有声明此项能力。',
      USER_ACTION_REQUIRED: '请点击对应的按钮执行操作。',
      UNSUPPORTED_PLATFORM: '当前平台暂不支持此功能。',
      THEME_TIMEOUT: '读取超时，请稍后刷新。',
      BUSY: '鲸鲸正忙，请稍后重试。'
    })[error?.code] || fallback;
  }
  function goodLinks(value) {
    return Array.isArray(value) && value.length > 0 && value.length <= 4 &&
      value.every(k => typeof k === 'string' && (known(k) || controls?.actions.has(k) || featureMap.has(k))) && new Set(value).size === value.length;
  }
  const opaqueDialogs = matchMedia('(prefers-reduced-transparency: reduce), (forced-colors: active)');
  const dialogLayouts=['wrap','row','stack'];
  const dialogNames=['右侧排列','左右等宽','上下排列'];
  let lastDialogs='';
  function dialogMode(custom=prefs.dialogCustom) {
    const style={layout:dialogLayouts[prefs.dialogLayout],opacity:prefs.glassStyle ? .975 : .935};
    const mode=prefs.night?'dark':'light';
    if (prefs.night) style.dark=custom[mode]||{};
    else Object.assign(style,custom[mode]||{});
    return {dark:prefs.night,still:!smooth(),solid:prefs.solid||opaqueDialogs.matches,style};
  }
  function activeLayout(){
    const key=prefs.night?'dark':'light';
    const custom=dialogLayouts.indexOf(prefs.dialogCustom[key]?.layout);
    return custom<0?prefs.dialogLayout:custom;
  }
  function selectLayout(index){
    const key=prefs.night?'dark':'light';
    const current=prefs.dialogCustom[key];
    if(!current?.layout)return savePref('dialogLayout',index);
    return savePref('dialogCustom',{...prefs.dialogCustom,[key]:{...current,layout:dialogLayouts[index]}});
  }
  function syncDialogs(){
    const input=$('input[name=popupLayout][value="'+activeLayout()+'"]');
    if(input)input.checked=true;
    if(!capabilities.dialogStyle||!sdk.dialogs?.configure)return;
    const mode=dialogMode();
    const key=JSON.stringify(mode);
    if(lastDialogs===key)return;
    lastDialogs=key;
    sdk.dialogs.configure(mode).catch(()=>{
      if(lastDialogs!==key)return;
      lastDialogs='';
      sdk.dialogs.configure(dialogMode({})).catch(()=>{});
    });
  }
  async function previewLayout(style,danger=false,example) {
    const layout=activeLayout();
    const common={
      title:example?.title||'弹窗按钮 · '+dialogNames[layout],
      variant:example?.variant||(danger?'danger':'whalehausPreview'),
      confirm:example?.confirm?.length<=40?example.confirm:danger?'删除':'确定',
      cancel:'取消',
      style:style||{layout:dialogLayouts[layout]}
    };
    try{
      if(example?.prompt){
        await sdk.dialogs.prompt({...common,label:'名称',initial:'午后的鲸鲸'});
      }else{
        await sdk.dialogs.confirm({...common,danger,
          message:'这是当前样式的预览。点击任一按钮都会关闭窗口，不会修改你的设置。'});
      }
    }catch(error){toast(hint(error,'无法打开弹窗预览。'));}
  }
  function editDialogs() {
    const key=prefs.night?'dark':'light';
    window.openDialogStudio({sdk,el,button,icon,night:prefs.night,current:prefs.dialogCustom[key]||{},
      layout:dialogLayouts[prefs.dialogLayout],opacity:prefs.glassStyle ? .975 : .935,
      preview:previewLayout,save:async patch=>{
        const custom={...prefs.dialogCustom,[key]:patch};
        const mode=dialogMode(custom);
        await sdk.dialogs.configure(mode);
        lastDialogs=JSON.stringify(mode);
        await savePref('dialogCustom',custom);
      }});
  }
  function updatePref(key, value) {
    if(key==='dialogCustom'){
      prefs.dialogCustom=value&&typeof value==='object'&&!Array.isArray(value)?value:{};
      syncDialogs();
      return;
    }
    if(key==='dialogLayout'){
      prefs.dialogLayout=[1,2].includes(value)?value:0;
      syncDialogs();
      return;
    }
    if (key === 'glassStyle') {
      const preset=value===1 ? 1:0;
      if (preset===prefs.glassStyle) return;
      prefs.glassStyle=preset;
      syncDialogs();
      root.dataset.glassPreset = prefs.glassStyle ? 'ios27' : 'thick';
      backdrop?.refresh();
      const input = $('input[name=material][value="' + prefs.glassStyle + '"]');
      if (input) input.checked = true;
      return;
    }
    if (key === 'links') {
      prefs.links = goodLinks(value) ? value.slice() : defaultLinks;
      renderFavorites();
      return;
    }
    if (prefs[key]===(value===true)) return;
    prefs[key] = value === true;
    root.classList.toggle(key, prefs[key]);
    if (key === 'night') {
      root.dataset.glassTone = prefs.night ? 'dark' : 'light';
      $('#night use').setAttribute('href', prefs.night ? '#i-sun' : '#i-night');
      const mode=prefs.night?'切换至浅色':'切换至深色';
      $('#night span').textContent=mode;
      $('#night').title='玻璃主题 · '+mode;
      $('#night').setAttribute('aria-pressed', String(prefs.night));
    }
    if (key === 'compact') narrow();
    if (key==='still' || key==='night')syncStyle();
    if (['night','solid','still'].includes(key))syncDialogs();
    if (key === 'still') {
      window.LiquidGlass?.setPreferences({motion:prefs.still ? 'reduced':'auto'});
      settleMotion();
    }
    if (key==='solid' && prefs.solid){restLens?.();resetTouch?.();}
    if (key === 'solid') window.LiquidGlass?.setPreferences({transparency:prefs.solid ? 'reduced':'auto'});
    if (key==='solid'||key==='night'||key==='compact') backdrop?.refresh();
    for (const control of $$('[data-pref="' + key + '"]')) {
      control.checked = prefs[key];
      control.setAttribute('aria-checked', String(prefs[key]));
    }
  }
  async function readPref(key) {
    if (!capabilities.storage || !Object.hasOwn(prefs,key)) return;
    const ticket = revisions[key] = (revisions[key] || 0) + 1;
    try {
      const value = await sdk.storage.get(key);
      if (ticket === revisions[key] && !events.signal.aborted) updatePref(key,value);
    } catch { /* 存储不可用时仍保留本次会话中的选择。 */ }
  }
  // 侧栏和正文各自只改一次布局。中途反向时从屏幕上的实际位置接着走。
  let settlingUntil=0;
  const reflows=new Map();
  const region=()=>['#title','#date','#details','#home'].map(id=>$(id)).filter(e=>e&&!e.hidden&&e.offsetWidth);
  function resizeRail(update) {
    if (!active || !smooth() || mobile.matches || mini.matches) {update();return;}
    const items=region().map(e=>[e,e.getBoundingClientRect()]);
    for (const motion of reflows.values())motion.cancel();
    reflows.clear();
    settlingUntil=now()+340;
    update();
    const layout=items.map(([e,before])=>[e,before,e.getBoundingClientRect()]);
    for (const [e,from,to] of layout){
      if(!to.width || !from.width)continue;
      const dx=from.left-to.left, dy=from.top-to.top;
      const scale=e.id==='details'||e.id==='home'?from.width/to.width:1;
      if(Math.abs(dx)+Math.abs(dy)<.2 && Math.abs(1-scale)<.001)continue;
      const animate=play(e,[
        {transform:'translate3d('+dx+'px,'+dy+'px,0) scaleX('+scale+')'},
        {transform:'none'}
      ],320,'cubic-bezier(.22,.76,.19,1)');
      reflows.set(e,animate);
      const done=()=>{if(reflows.get(e)===animate)reflows.delete(e);};
      animate.finished.then(done,done);
    }
  }
  async function savePref(key, value) {
    revisions[key] = (revisions[key] || 0) + 1;
    if(key==='compact')resizeRail(()=>updatePref(key,value));
    else updatePref(key,value);
    if (capabilities.storage) {
      try { await sdk.storage.set(key,value); return; }
      catch { /* 保留已经显示的值，明确提示本次没有持久化。 */ }
    }
    toast('本次更改仅在当前工作台生效。');
  }
  function changeNight() {
    settlingUntil=now()+(smooth()?260:0);
    return savePref('night',!prefs.night);
  }

  function onStorage(event) {
    const changed = event.key ? [event.key] : event.keys || Object.keys(prefs);
    for (const k of changed) readPref(k);
  }
  function makeNav() {
    const nav = $('#nav');
    const cursor = el('div');
    cursor.id = 'cursor';
    cursor.setAttribute('aria-hidden','true');
    nav.append(cursor);
    for (const key of keys) {
      if (key === 'bridge') nav.append(el('hr'));
      if (key === 'themes') nav.append(el('div','nav-gap'));
      const item = button('nav-link',null,'go',key);
      setLabel(item,label(key));
      item.append(icon(key),el('span','',label(key)));
      nav.append(item);
    }
    for (const [key,name] of Object.entries(stats)) {
      const n = el('strong','','—');
      n.id = key;
      $('#counters').append(el('div','count',el('span','',el('i',key),name),n));
    }
    for (const [key,name] of [['chip','鲸鲸内核'],['bridge','微信桥接'],['chat','微信客户端']]) {
      const value = el('b','','—');
      value.id = 'signal-' + key;
      $('#signals').append(el('div','signal',icon(key),name,value));
    }
  }
  function renderFavorites() {
    const c = $('#shortcuts');
    c.style.setProperty('--items', String(prefs.links.length));
    c.replaceChildren(...prefs.links.map((key,i) => {
      const op = controls.actions.get(key);
      const f = featureMap.get(key);
      const target = op?.page || f?.page || key;
      const here = op?.available;
      const link = button('quick color-' + i,null,here ? 'quick' : f ? 'feature' : 'go',here || f ? key:target);
      const title = here ? op.name : f?.label || label(target);
      link.title = title;
      link.append(el('span','emblem',icon(target)),el('span','',title),icon('right'));
      return link;
    }));
  }
  const layoutMotion=new Set();
  const glide='cubic-bezier(.2,.73,.24,1)';
  function play(element,frames,duration,easing=glide) {
    const animation=element.animate(frames,{duration,easing});
    layoutMotion.add(animation);
    animation.onfinish=animation.oncancel=()=>layoutMotion.delete(animation);
    return animation;
  }
  let cursorMotion;
  function alignCursor(animate = false) {
    const current=$('#nav [aria-current]'), cursor=$('#cursor');
    if (!current || !cursor || !current.offsetHeight) return;
    const y=current.offsetTop;
    const last=Number(cursor.dataset.y ?? y);
    // 侧栏尺寸观察器可能在动画中回调。目标没动时不能重置播放进度。
    if(cursor.dataset.y!==undefined && y===last)return;
    const running=cursorMotion?.playState==='running'||cursorMotion?.pending;
    const from=running?new DOMMatrixReadOnly(getComputedStyle(cursor).transform).m42:last;
    cursor.dataset.y=y;
    const at=value=>'translate3d(0,'+value+'px,0)';
    cursor.style.transform=at(y);
    cursorMotion?.cancel();
    const distance=Math.abs(y-from);
    if (!animate || !smooth() || distance<2) return;
    const duration=220+Math.min(118,Math.sqrt(distance)*4.8);
    const stretch=Math.min(.17,distance/current.offsetHeight*.05);
    // 保留当前插值位置。快速折返和跨栏跳转共用同一段轨迹。
    cursorMotion=play(cursor,[
      {transform:at(from)+' scale(1,1)'},
      {transform:at((y+from)/2)+' scale(.96,'+(1+stretch)+')',offset:.5},
      {transform:at(y+Math.sign(y-from)*Math.min(3,distance*.018))+' scale(1.015,.98)',offset:.84},
      {transform:at(y)+' scale(1,1)'}
    ],duration,'cubic-bezier(.24,.72,.26,1)');
  }
  let tabFlight, tabResize;
  function moveTab(tabs,from) {
    const selected=$('[aria-pressed=true]',tabs);
    if(!selected)return;
    let marker=$('.tab-marker',tabs);
    if(!marker){
      marker=el('i','tab-marker');
      marker.setAttribute('aria-hidden','true');
      tabs.append(marker);
      tabResize?.disconnect();
      tabResize=new ResizeObserver(()=>{
        const b=$('[aria-pressed=true]',tabs);
        if(b && (marker.offsetLeft!==b.offsetLeft || marker.offsetTop!==b.offsetTop ||
           marker.offsetWidth!==b.offsetWidth || marker.offsetHeight!==b.offsetHeight))moveTab(tabs);
      });
      tabResize.observe(tabs);
      for(const btn of $$('.section-tab',tabs))tabResize.observe(btn);
    }
    tabFlight?.cancel();
    const x=selected.offsetLeft,y=selected.offsetTop,w=selected.offsetWidth,h=selected.offsetHeight;
    Object.assign(marker.style,{left:x+'px',top:y+'px',width:w+'px',height:h+'px'});
    if(!from || !smooth()||!w || !h)return;
    const dx=from.x-x,dy=from.y-y;
    if(Math.abs(dx)+Math.abs(dy)<1)return;
    const pinch=Math.min(.19,Math.abs(dx)/Math.max(w,1)*.07);
    const frame=(p,s,t)=>'translate3d('+(dx*(1-p))+'px,'+(dy*(1-p))+'px,0) scale('+s+','+t+')';
    tabFlight=play(marker,[
      {transform:frame(0,from.w/w,from.h/h)},
      {transform:frame(.58,1+pinch,.94),offset:.47},
      {transform:frame(1.012,.985,1.02),offset:.85},
      {transform:'none'}
    ],300,'cubic-bezier(.24,.7,.28,1)');
  }
  function tabBox(tabs) {
    const marker=$('.tab-marker',tabs);
    if(!marker)return;
    const value=getComputedStyle(marker).transform;
    const matrix=value==='none'?new DOMMatrixReadOnly():new DOMMatrixReadOnly(value);
    return {x:marker.offsetLeft+matrix.m41,y:marker.offsetTop+matrix.m42,
            w:marker.offsetWidth*matrix.a,h:marker.offsetHeight*matrix.d};
  }

  function drawer(open) {
    const show = mobile.matches && open;
    root.classList.toggle('drawer', show);
    $('#rail').inert = mobile.matches && !show;
    $('#workspace').inert = show;
    $('#mobileMenu').setAttribute('aria-expanded', String(show));
    if (show) $('#nav [aria-current]')?.focus();
  }
  function narrow() {
    drawer(false);
    setLabel($('#collapse'),mobile.matches ? '关闭菜单' : prefs.compact ? '展开侧栏' : '收起侧栏');
    alignCursor();
  }

  function clock() {
    const d = new Date();
    const text = (d.getMonth()+1) + ' 月 ' + d.getDate() + ' 日　星期' + '日一二三四五六'[d.getDay()];
    if ($('#date').textContent !== text) $('#date').textContent = text;
    let value = '';
    if (runtime.running && Number.isFinite(runtime.uptimeSeconds) && runtime.uptimeSeconds >= 0) {
      const sec = Math.floor(runtime.uptimeSeconds + Math.max(0,now()-timeAt)/1000);
      const days = Math.floor(sec / 86400);
      value = (days ? days + ' 天 ' : '') + [Math.floor(sec/3600)%24,Math.floor(sec/60)%60,sec%60].map(pad).join(':');
    }
    $('.uptime').classList.toggle('days',value.includes('天'));
    $('.uptime').classList.toggle('offline',!runtime.running);
    if ($('#duration').textContent !== value) $('#duration').textContent = value;
    if ($('#duration').hidden!==!value) $('#duration').hidden = !value;
  }
  function signal(id, text, mode) {
    const node = $('#signal-' + id);
    node.textContent = text;
    node.className = mode;
  }
  function renderRuntime(s) {
    timeAt = now();
    runtime = s;
    matchCharacter(s);
    const running = s.running === true;
    const ready = running && s.ready;
    const bridge = ready && s.bridgeConnected;
    const online = bridge && s.wechatConnected;
    const title = s.busy ? '正在处理' : !running ? '鲸鲸休息中' : !ready ? '鲸鲸启动中' :
      !bridge ? '桥接未连接' : !online ? '微信未连接' : '鲸鲸在线';
    if ($('#headline').textContent !== title) $('#headline').textContent = title;
    $('#timeLabel').textContent = running ? '运行时长' : s.busy ? '请稍候' : '点击电源键唤醒鲸鲸';
    const trouble = ready && !s.busy && !online;
    const link = $('#statusLink');
    link.dataset.feature = trouble ? 'bridge.accounts' : 'status.overview';
    $('span',link).textContent = trouble ? '检查连接' : '状态详情';
    link.title = trouble ? '检查微信连接' : '查看最近动态、用量和主机控制';
    $('#power').disabled = !!s.busy;
    signal('chip', !running ? '已停止' : ready ? '已就绪' : '未就绪', !running ? '' : ready ? 'good' : 'wait');
    signal('bridge', bridge ? '已连接' : '未连接', bridge ? 'good' : ready ? 'wait' : '');
    signal('chat', online ? '已连接' : '未连接', online ? 'good' : bridge ? 'wait' : '');
    clock();
  }
  function displayStats(summary, note = '') {
    for (const key of Object.keys(stats)) {
      const n = summary?.counters?.[key];
      const figure = $('#' + key);
      const available = Number.isSafeInteger(n) && n >= 0;
      const exact = available ? num(n) : '—';
      figure.textContent = available && n >= 100000 ? new Intl.NumberFormat('zh-CN',{notation:'compact',maximumFractionDigits:1}).format(n) : exact;
      figure.title = exact;
      figure.classList.toggle('long',figure.textContent.length >= 6);
      figure.parentNode.classList.toggle('bad', key === 'failed' && available && n > 0);
    }
    lastStats = summary ? new Date() : null;
    $('#statsMsg').textContent = note;
    $('#lastRead').textContent = lastStats ? '最近更新　' + stamp(lastStats) : note || '尚未取得统计。';
  }

  function panel(title, ...nodes) {
    return el('section','panel glass detail-panel',el('div','section-head',el('h2','',title)),...nodes);
  }
  function rows(entries) {
    return el('div','entries',...entries.map(([key,value]) =>
      el('div','entry',el('span','',key),el('b','',value ?? '—'))));
  }
  function showPrefs(host) {
    const group = el('div','preferences');
    const switches = [
      ['night','深色模式','同步调整工作台和功能区的配色。'],
      ['still','减少动态效果',reduced.matches ? '系统已启用减少动态效果。' : '停用漂浮、回弹和切页动画。'],
      ['solid','降低透明度','加实玻璃底色，减少背景干扰。'],
      ['compact','收起侧栏文字','窄窗口会自动缩成图标栏。']
    ];
    const material = controls.choice('material',[[0,'晶透'],[1,'柔雾']],prefs.glassStyle,v=>savePref('glassStyle',v));
    material.setAttribute('aria-label','玻璃材质');
    group.append(el('div','material',el('b','','玻璃材质'),material));
    for (const [key,name,desc] of switches) {
      const {line,input}=controls.toggle(name,prefs[key],desc);
      input.dataset.pref=key;
      input.setAttribute('aria-checked',String(prefs[key]));
      line.prepend(icon(({still:'motion',solid:'eye',compact:'panel'})[key] || key));
      input.addEventListener('change',()=>{
        if (key==='night') changeNight(line);
        else savePref(key,input.checked);
      });
      group.append(line);
    }
    if (sdk.dialogs?.confirm && capabilities.dialogs) {
      const groupLabel=button('text-btn','预览弹窗');
      groupLabel.addEventListener('click',()=>previewLayout());
      const editButton=button('text-btn','自定义弹窗');
      editButton.prepend(icon('edit'));
      editButton.addEventListener('click',editDialogs);
      const layouts=controls.choice('popupLayout',[[0,'靠右'],[1,'等宽'],[2,'纵向']],activeLayout(),selectLayout);
      layouts.setAttribute('aria-label','弹窗按钮排列');
      if(!sdk.dialogs.catalog||!sdk.dialogs.resolve)editButton.hidden=true;
      group.append(el('div','material popup-layout',editButton,layouts,groupLabel));
    }
    const edit = button('text-btn','编辑快捷入口','action','edit');
    edit.append(icon('right'));
    const about = panel('鲸鲸 · 玻璃构成', rows([['主题版本','2.4.0'],['鲸鲸版本', app.version],
      ['主题接口',app.sdkVersion],['原创角色','上善无形']]),edit);
    // The glass renderer owns both pseudo-elements. Allocate actual layout
    // space to the illustrations so neither can sit over a switch.
    const appearance = panel('工作台外观',group);
    for (const card of [appearance,about]) {
      const art = el('div','pref-art');
      art.setAttribute('aria-hidden','true');
      card.append(art);
    }
    host.append(el('div','columns',appearance,about));
  }
  // The launcher owns the feature catalog. The theme owns how it is arranged.
  let features = [], featureMap = new Map(), current = '', handle, toolbar;
  const recent = new Map();
  let desk, focusPath;
  const local = {id:'themes.glass',page:'themes',label:'玻璃与动效',keywords:'透明度 晶透 侧栏 夜间 弹窗 按钮 边框 字体',actions:[]};
  const firstChoice = {persona:'persona.profile', themes:local.id};
  const shortcuts = {
    'status.overview':['power'], 'persona.presets':['create-preset','presets'],
    'persona.profile':['edit-persona'], 'stickers.gallery':['rescan'],
    'voice.delivery':['voice-rules'], 'voice.model':['voice-choices'],
    'moments.publish':['publication'], 'moments.cache':['feed'],
    'reminders.list':['new-reminder','reminder-list'], 'reminders.rules':['reminder-rules'],
    'bridge.console':['restart-bridge'], 'diagnostics.checks':['runtime'],
    'settings.api.chat':['sampling'], 'settings.admin':[], 'settings.system':['base'], 'settings.advanced.group':['pacing'], 'themes.builtin':[]
  };
  const highlights = {
    'persona.owners':['addOwner','添加主人'], 'persona.memory':['memoryChats','读取会话'],
    'stickers.gallery':['add','添加图片'], 'diagnostics.logs':['export','导出日志'],
    'diagnostics.checks':['uia','UIA 自检'], 'diagnostics.environment':['data','数据目录'],
    'plugins.overview':['install','安装本地包'], 'bridge.scope':['contacts','选择联系人'],
    'voice.model':['preview','试听'], 'reminders.group':['pickGroups','选择群聊'],
    'settings.advanced.runtime':['importMemory','转换旧版记忆']
  };
  const featureStyle = () => ({
    dark:prefs.night, still:!smooth(), accent:prefs.night?'#85B8FF':'#184FDF'
  });
  function featureIssue(e) {
    return ({
      USER_CANCELLED:'已取消', STICKERS_OPERATION_FAILED:'图库暂不可用，请检查内核与图库开关。',
      PERSONA_OPERATION_FAILED:'暂时无法读取人设，请检查连接。', FEATURE_UNAVAILABLE:'请检查当前功能的启用条件或等待加载完成。',
      FEATURE_BUSY:'正在处理另一项操作，请稍后再试。',
      SAVE_PENDING:'尚有更改未保存，已保留当前编辑区。请检查输入后重试。'
    })[e?.code] || hint(e,'暂时无法打开该功能，请重试。');
  }
  function syncStyle() {
    for (const slot of [toolbar]) slot?.update(featureStyle()).catch(error=>{
      if (error.code !== 'FEATURE_INACTIVE') toast(featureIssue(error));
    });
  }
  async function invoke(action) {
    if (!handle || !featureMap.get(current)?.actions.includes(action)) return;
    try { await handle.invoke(action); }
    catch (error) { if (error.code !== 'USER_CANCELLED') toast(featureIssue(error)); }
  }
  function featureButton(item) {
    const b = button('section-tab',item.label,'feature',item.id);
    b.setAttribute('aria-pressed',String(item.id === current));
    b.title = item.label;
    return b;
  }
  function workHeader(item, list) {
    const sub = el('div','work-heading');
    const number = el('span','chapter',pad(list.indexOf(item)+1));
    sub.append(number,el('h2','',item.label),el('i','accent-dot'));
    const art = el('span','mark',el('i'),el('i'),el('i'));
    art.setAttribute('aria-hidden','true');
    const ops = controls.shortcuts(page,shortcuts[current] || [],item.id);
    if (item.id === 'themes.glass') {
      const edit = button('pill','常用入口','action','edit');
      edit.prepend(icon('edit'));
      ops.append(edit);
    }
    const quick = highlights[item.id] ||
      (item.id.startsWith('settings.api.') ? ['test','测试连接'] : null);
    if (quick && capabilities.featuresInvoke && item.actions.includes(quick[0])) {
      const b = button('pill primary',quick[1],'invoke',quick[0]);
      b.prepend(icon(({preview:'play',install:'plus',add:'plus',addOwner:'plus',
        contacts:'persona',test:'chip',pickGroups:'chat'})[quick[0]] || 'right'));
      ops.append(b);
    }
    if (capabilities.featuresInvoke && item.actions.length>1) {
      const menu=button('pill more-commands','','action','commands');
      menu.setAttribute('aria-label',item.label+'的全部操作');
      menu.setAttribute('aria-haspopup','dialog');
      menu.title='全部操作';
      menu.append(art,el('span','menu-label','更多'));
      ops.append(menu);
      sub.append(ops);
    } else {
      sub.append(ops,art);
    }
    for(const element of $$('.glass',ops)) element.dataset.glassTier='b';
    return sub;
  }
  function pageShell(ready,travel) {
    const details = $('#details');
    const item = featureMap.get(current);
    if (!item) { details.replaceChildren(); return; }
    const samePage = details.dataset.area===page;
    details.dataset.area = page;
    const list = features.filter(f=>f.page===page);
    const heading = workHeader(item,list);
    let tabs = $('.section-tabs',details);
    const before=samePage && smooth() && tabs && tabBox(tabs);
    let direction=0;
    if (samePage && tabs) {
      for(const button of $$('[data-feature]',tabs)){
        const pressed=String(button.dataset.feature===item.id);
        if(button.getAttribute('aria-pressed')!==pressed)button.setAttribute('aria-pressed',pressed);
      }
    } else {
      if (!tabs) {
        tabs=el('nav','section-tabs');
        details.prepend(tabs);
      }
      tabs.setAttribute('aria-label',label(page)+'的功能');
      const buttons=list.map(featureButton);
      if (page==='status') buttons.unshift(button('section-tab','返回工作台','go','status'));
      tabs.replaceChildren(...buttons);
    }
    const selected=$('[aria-pressed=true]',tabs);
    if(before && selected)direction=-Math.sign((before.y-selected.offsetTop)||(before.x-selected.offsetLeft));
    moveTab(tabs,before);
    if(smooth())play(heading,[{opacity:.28,transform:'translate3d(0,16px,0)'},{opacity:1,transform:'none'}],300);
    if (item.id === local.id) {
      details.replaceChildren(tabs);
      const box = el('div','theme-options');
      details.append(heading,box);
      showPrefs(box);
    } else {
      // 常驻玻璃底片只包围同一份 DOM 标题和正文，侧栏变化无需对齐另一层表单。
      const panel=$('.editor-panel',details);
      let slot;
      if (panel) {
        slot=$('.feature-slot',panel);
        $('.work-heading',panel).replaceWith(heading);

      } else {
        slot=el('div','feature-slot');
        slot.setAttribute('role','region');
        slot.addEventListener('whale:featureerror',e=>toast(featureIssue(e.detail)));
        const lens=el('div','work-lens');
        lens.setAttribute('aria-hidden','true');
        if (details.children.length>1) details.replaceChildren(tabs);
        details.append(el('section','editor-panel',lens,heading,slot));
      }
      slot.setAttribute('aria-label',item.label);
      $('#workspace').scrollTop=0;
      handle=desk.show(slot,item,{ready,focusPath,direction:direction||travel});
    }
    tabs.querySelector('[aria-pressed=true]')?.scrollIntoView({block:'nearest',inline:'nearest'});
    backdrop?.refresh();
  }
  function schedulePoll() {
    clearTimeout(nextPoll);
    if (!active || document.hidden || current || page !== 'status' || !capabilities.diagnosticsRead) return;
    nextPoll = setTimeout(() => readPage(), 30000);
  }
  async function readPage(force=false,quiet=false) {
    if (!active) return;
    const token = ++requestId;
    clearTimeout(nextPoll);
    const refresh = $('#refresh');
    refresh.setAttribute('aria-busy',String(force));
    try {
      if (force) {
        const before = runtimeVersion;
        const value = await sdk.runtime.getStatus();
        if (token !== requestId) return;
        if (runtimeVersion === before) renderRuntime(value);
      }
      if (!current && page==='status') {
        if (!capabilities.diagnosticsRead) {
          displayStats(null,'未授权读取统计数据。');
          return;
        }
        const data = await sdk.diagnostics.summary();
        if (token===requestId) displayStats(data);
      } else if (force && current === local.id) {
        await Promise.all(Object.keys(prefs).map(readPref));
        syncDialogs();
      } else if (force && !quiet && handle) {
        if (featureMap.get(current)?.actions.includes('refresh'))return await invoke('refresh');
        return await handle.refresh();
      }
      if (force && !quiet && token===requestId) toast('已刷新');
    } catch (error) {
      if (token !== requestId) return;
      const reason=hint(error,'数据暂不可用，请稍后刷新。');
      if (!current) displayStats(null,reason);
      if (force) toast(reason);
    } finally {
      if (token===requestId) {
        refresh.removeAttribute('aria-busy');
        schedulePoll();
      }
    }
  }
  function drawPage(key,first=false) {
    const home = key === 'status' && !current;
    const inDrawer = root.classList.contains('drawer');
    drawer(false);
    page = key;
    root.classList.toggle('inside',!home);
    $('#title').textContent = home ? label(key) : key==='status' ? '运行状态' : label(key);
    $('#date').hidden = !home;
    $('#home').hidden = !home;
    $('#details').hidden = home;
    document.title = label(key) + ' · 鲸鲸';
    for (const item of $$('.nav-link')) {
      if (key === item.dataset.go) item.setAttribute('aria-current','page');
      else item.removeAttribute('aria-current');
    }
    alignCursor(!first);
    $('#nav [aria-current]').scrollIntoView({block:'nearest'});
    if (!home)restLens?.();
    if (home) {
      $('#details').replaceChildren();
      clock();
      backdrop?.refresh();
    }
    $('#workspace').scrollTop = 0;
    if (!first) {
      if (inDrawer || !$('#rail').contains(document.activeElement)) $('#title').focus({preventScroll:true});
      if (home && smooth()) $('.hero-body').animate([
        {opacity:.5,transform:'translateY(8px)'},{opacity:1,transform:'translateY(0)'}
      ],{duration:240,easing:'cubic-bezier(.17,.74,.29,1)'});
    }
  }
  let navTask=Promise.resolve(), desired;
  const sent=new Map();
  function selectInHost(key,change) {
    desired=key;
    navTask=navTask.catch(()=>{}).then(async()=>{
      if(!active||change!==prevCommand||desired!==key)return;
      sent.set(key,now());
      try {await sdk.navigation.navigate(key);}
      catch(error){sent.delete(key);throw error;}
    });
    return navTask;
  }
  function navigate(key,feature='',source='user',field) {
    if (!active || !known(key) || (feature && featureMap.get(feature)?.page!==key)) return;
    const id=feature || (key==='status' ? '' :
      recent.get(key) || firstChoice[key] || features.find(f=>f.page===key)?.id);
    if (id && featureMap.get(id)?.page!==key)return;
    if (source!=='retry' && source!=='first' && key===page && current===id &&
        focusPath===field && (!id || id===local.id || handle)){
      drawer(false);
      return handle?.loaded;
    }
    const change=++prevCommand;
    const last=keys.indexOf(page);
    const direction=Math.sign(keys.indexOf(key)-last)||1;
    handle?.dispose();
    handle=undefined;
    // 先让主题同步响应。等待宿主选择页面只影响依赖当前页权限的请求。
    const ready=(source==='user'||source==='retry')&&capabilities.themeNavigation?
      selectInHost(key,change):Promise.resolve();
    ready.catch(error=>{if(active&&change===prevCommand)toast(featureIssue(error));});
    current=id;
    focusPath=field;
    if(id)recent.set(key,id);
    drawPage(key,source==='first');
    if(id && id!==local.id)pageShell(ready,direction);
    else{
      desk.leave().catch(()=>{});
      if(id)pageShell(ready,direction);
    }
    readPage();
    return handle?.loaded || ready;
  }
  function openFeature(id,source='user') {
    const f = featureMap.get(id);
    if (f) return navigate(f.page,id,source);
  }
  function updateChoices() {
    for (const b of $$('.choice')) {
      const rank = selection.indexOf(b.dataset.choice);
      b.setAttribute('aria-pressed',String(rank !== -1));
      $('.rank',b).textContent = rank < 0 ? '' : String(rank+1);
      b.disabled = rank < 0 && (selection.length === 4 || b.hasAttribute('data-unavailable'));
    }
    const picked = $('#picked');
    const index = Array.from(picked.children).indexOf(document.activeElement);
    picked.replaceChildren(...selection.map((key,i)=>{
      const name = controls.actions.get(key)?.name || featureMap.get(key)?.label || label(key);
      const chip = button('picked',name,'choice',key);
      chip.append(icon('close'));
      setLabel(chip,'移除第 '+(i+1)+' 项 · '+name);
      return chip;
    }));
    if (index>=0) (picked.children[Math.min(index,selection.length-1)] || $('#reset')).focus();
    $('#save').disabled = !selection.length;
    $('#selection').textContent = selection.length + ' / 4';
  }
  function editLinks() {
    selection = prefs.links.slice();
    const choices = $('#choices');
    const makeChoice = (key,page,text) => {
      const btn = button('choice',null,'choice',key);
      btn.append(icon(page),text,el('span','rank'));
      return btn;
    };
    const actions = [];
    for (const [key,op] of controls.actions) {
      if (op.id === 'runtime' || (!op.available && !selection.includes(key))) continue;
      const btn = makeChoice(key,op.page,op.name);
      if (!op.available) {
        btn.dataset.unavailable = '';
        btn.title = '此操作暂不可用，可进入对应功能区。';
      }
      actions.push(btn);
    }
    choices.replaceChildren(...(actions.length ? [el('h3','','主题内操作'),...actions] : []),
      el('h3','','页面'),...keys.map(k=>makeChoice(k,k,label(k))),
      ...keys.flatMap(k=>[el('h3','',label(k)),...features.filter(f=>f.page===k).map(f=>makeChoice(f.id,k,f.label))]));
    choices.scrollTop = 0;
    updateChoices();
    sdk.dialogs?.decorate?.($('#editor'),'shortcuts');
    $('#editor').showModal();
  }
  function choose(index) {
    chosen = index;
    for (const [i, item] of $$('.result').entries()) {
      item.setAttribute('aria-selected',String(chosen === i));
      if (chosen === i) {
        $('#query').setAttribute('aria-activedescendant',item.id);
        item.scrollIntoView({block:'nearest'});
      }
    }
  }
  function filterPages() {
    const term = $('#query').value.trim().toLowerCase();
    matches=controls.results(term,searchMode,keys,pages);
    const results = $('#results');
    $('#query').removeAttribute('aria-activedescendant');
    results.replaceChildren(...matches.map((match,index) => {
      const {page:key,name,run,feature,field}=match;
      const entry = el('div','result',icon(key),el('span','',name),
        run || feature ? el('small','',field ? featureMap.get(feature).label : label(key)+(run?' · 操作':'')):null,icon('right'));
      entry.dataset.result = index;
      entry.id = 'find-' + (run || feature ? 'op-'+index:key);
      entry.setAttribute('role','option');
      return entry;
    }));
    if (!matches.length) results.append(el('p','empty muted','没有匹配的功能'));
    choose(0);
  }
  function openResult(index) {
    const match=matches[index];
    if (!match) return;
    $('#finder').close();
    if (match.run) return match.run();
    return navigate(match.page,match.feature,'user',match.field);
  }
  function find() {
    if (!active || $('dialog[open]')) return;
    drawer(false);
    searchMode = 'pages';
    // 搜索框保留原生单选和键盘导航。复用分类栏，避免首次打开要测量一层额外透镜。
    const holder=$('#findModes');
    if(!holder.firstElementChild) {
      const modes=controls.choice('findModes',[['pages','全部'],['actions','操作'],['features','功能区']],searchMode,v=>{
        if(searchMode===v)return;
        searchMode=v;
        filterPages();
        $('#query').focus();
      },'find-segments');
      modes.setAttribute('aria-label','功能分类');
      holder.append(modes);
    } else {
      $('input[value="pages"]',holder).checked=true;
    }
    const query=$('#query');
    query.autofocus=true;
    query.value='';
    filterPages();
    $('#results').scrollTop=0;
    sdk.dialogs?.decorate?.($('#finder'),'search');
    $('#finder').showModal();
    if(document.activeElement!==query)query.focus({preventScroll:true});
  }
  function keypress(e) {
    if (e.isComposing || e.keyCode === 229) return;
    if((e.ctrlKey||e.metaKey) && e.key.toLowerCase()==='s' && handle?.submit && !$('dialog[open]')){
      e.preventDefault();handle.submit();return;
    }
    const dialog = $('dialog[open]');
    if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'k') {
      e.preventDefault();
      if (!dialog) find();
      return;
    }
    // 输入框有搜索词时，Chromium 会先吞下 Esc。命令面板始终一次退出。
    if (dialog === $('#finder') && e.key === 'Escape') {
      e.preventDefault();
      dialog.close();
      return;
    }
    if (dialog === $('#finder') && e.target === $('#query') && matches.length) {
      if (['ArrowDown','ArrowUp'].includes(e.key)) {
        e.preventDefault();
        choose((chosen + (e.key === 'ArrowDown' ? 1 : -1) + matches.length) % matches.length);
      } else if (e.key === 'Enter') {
        e.preventDefault();
        openResult(chosen);
      }
    } else if (!dialog && e.key === 'Escape' && root.classList.contains('drawer')) {
      drawer(false);
      $('#mobileMenu').focus();
    }
  }
  function click(e) {
    if (!active) return;
    const btn = e.target.closest('button,[role="option"]');
    if (!btn || btn.disabled) return;
    const d = btn.dataset;
    if (d.close !== undefined) {
      const parent = btn.closest('dialog');
      return parent.id === 'workshop' ? controls.close() : parent.close();
    }
    if (d.result !== undefined) return openResult(Number(d.result));
    if (d.go) {
      if (btn.closest('#finder')) $('#finder').close();
      return navigate(d.go);
    }
    if (d.quick) {
      const op = controls.actions.get(d.quick);
      if (op?.available) return op.run();
    }
    if (d.feature) return openFeature(d.feature);
    if (d.invoke) return invoke(d.invoke);
    if (d.action==='retry-feature') return openFeature(current,'retry');
    if (d.choice) {
      if (selection.includes(d.choice)) selection = selection.filter(k=>k!==d.choice);
      else if (selection.length < 4) selection.push(d.choice);
      updateChoices();
      return;
    }
    switch (d.action || btn.id) {
      case 'refresh': case 'reload': return readPage(true);
      case 'night': return changeNight();
      case 'power': return controls.runtimeMenu();
      case 'commands':
        return handle?.menu().catch(error=>{
          if (error.code!=='USER_CANCELLED') toast(featureIssue(error));
        });
      case 'search': return find();
      case 'info': sdk.dialogs?.decorate?.($('#about'),'about'); return $('#about').showModal();
      case 'mobileMenu': return drawer(true);
      case 'collapse': case 'shade':
        if (!mobile.matches) return savePref('compact',!prefs.compact);
        drawer(false);
        $('#mobileMenu').focus();
        break;
      case 'edit': return editLinks();
      case 'reset': selection = defaultLinks.slice(); updateChoices(); break;
      case 'save':
        if (goodLinks(selection)) { $('#editor').close(); savePref('links',selection); }
        break;
    }
  }
  function stop() {
    active = false;
    ++requestId;
    clearTimeout(nextPoll);
    clearTimeout(toastId);
    clearInterval(ticker);
    desk?.dispose();
    events.abort();
    styler?.disconnect();
    tabResize?.disconnect();
    for(const a of layoutMotion)a.cancel();
    window.LiquidGlass?.destroy();
    for (const off of unsub.splice(0)) if (typeof off === 'function') off();
  }
  function settleMotion() {
    if (smooth()) return;
    // CSS 媒体查询管不到已开始的 Web Animations，切换时须立即回到最终布局。
    resetTouch?.();
    for(const a of layoutMotion)a.cancel();
    for (const node of $$('#cursor,.hero-body,#details,.work-heading')) {
      for (const animation of node.getAnimations()) animation.cancel();
    }
    restLens?.();
  }
  // 桌面背景只由包内两张壁纸组成。固定区域复用库生成的 SVG 位移图，
  // 仅对对应的壁纸裁片做一次折射。正文、工具栏和用户数据始终独立渲染。
  function cacheBackdrop() {
    const scratch=document.createElement('canvas');
    const brush=scratch.getContext('2d');
    if (!brush || !('filter' in brush) || !window.LiquidGlass) return;
    const cache=new Map();
    const targets='.portrait,.metrics,.health,.favorites';
    let timer=0, frame=0, wallpaper, prepared, night, settleAt=0;
    const reducedGlass=matchMedia('(prefers-reduced-transparency: reduce)');
    const contrast=matchMedia('(forced-colors: active), (prefers-contrast: more)');
    const allowed=()=>!prefs.solid && !reducedGlass.matches && !contrast.matches;
    let pending=[];
    function dismiss(e) {
      const cached=cache.get(e);
      if (!cached)return;
      cached.picture.remove();
      cache.delete(e);
    }
    function schedule(ms=80) {
      clearTimeout(timer);
      cancelAnimationFrame(frame);
      pending=[];
      if(!document.hidden && !events.signal.aborted && allowed() && !root.classList.contains('inside')){
        timer=setTimeout(()=>{frame=requestAnimationFrame(prepare);},Math.max(ms,settleAt-now()));
      }
    }
    const layout=new ResizeObserver(()=>schedule(125));
    const optics=new MutationObserver(()=>schedule());
    let watched=[];
    function refresh(){
      const images=$$(targets);
      // 高频切换只更新编辑区内容，等导航动效结束再合成尚未生效的壁纸裁片。
      settleAt=settlingUntil;
      if(root.classList.contains('inside')){
        clearTimeout(timer);
        cancelAnimationFrame(frame);
        pending=[];
        return;
      }
      if (images.length!==watched.length || images.some((e,i)=>e!==watched[i])) {
        watched=images;
        layout.disconnect();
        optics.disconnect();
        for (const e of images) {
          layout.observe(e);
          optics.observe(e,{attributes:true,attributeFilter:['style','data-lg-ready','data-lg-tier']});
        }
      }
      for(const e of cache.keys()){
        if(!e.isConnected||!allowed()||night!==prefs.night)dismiss(e);
      }
      if(allowed()&&(!wallpaper||night!==prefs.night)){
        night=prefs.night;
        if(wallpaper)wallpaper.onload=wallpaper.onerror=null;
        const url=night?'midnight.png':'daylight.png';
        const known=prepared?.getAttribute('src')===url;
        const old=wallpaper;
        wallpaper=known?prepared:new Image();
        prepared=old;
        wallpaper.decoding='async';
        wallpaper.onload=()=>schedule();
        wallpaper.onerror=()=>root.classList.remove('cached-glass');
        if(!known)wallpaper.src=url;
      }
      schedule();
    }
    function prepare(){
      if(!wallpaper?.naturalWidth||!allowed()||document.hidden||root.classList.contains('inside'))return;
      const scale=Math.max(innerWidth/wallpaper.naturalWidth,innerHeight/wallpaper.naturalHeight);
      const width=wallpaper.naturalWidth*scale,height=wallpaper.naturalHeight*scale;
      for(const e of watched){
        if (!e.isConnected || !e.offsetWidth || !e.offsetHeight)continue;
        if (e.dataset.lgTier==='c') {dismiss(e);continue;}
        const box=e.getBoundingClientRect(), style=getComputedStyle(e,'::before');
        const left=-parseFloat(style.left)||0, top=-parseFloat(style.top)||0;
        const w=Math.ceil(box.width+left-parseFloat(style.right));
        const h=Math.ceil(box.height+top-parseFloat(style.bottom));
        if(!(w>0 && h>0)){dismiss(e);continue;}
        const filter=style.getPropertyValue('--_lg-bf').trim();
        if(!filter || filter==='none')continue;
        // Tier A 的占位模糊很快会被同尺寸的位移图替换，跳过这次重复采样。
        if(e.dataset.lgTier==='a' && !filter.includes('url('))continue;
        const x=Math.round((innerWidth-width)/2-box.x+left);
        const y=Math.round((innerHeight-height)/2-box.y+top);
        const key=[x,y,w,h,width,height,left,top,filter,night].join('/');
        if(cache.get(e)?.key!==key)pending.push({e,key,filter,x,y,left,top,w,h,width,height,
          extraX:w-box.width,extraY:h-box.height});
      }
      paintNext();
    }
    function paintNext(){
      if(!pending.length || !allowed() || document.hidden || root.classList.contains('inside'))return;
      const {e,key,filter,x,y,left,top,w,h,width,height,extraX,extraY}=pending.shift();
      if (e.isConnected && e.offsetWidth) {
        const picture=el('div','glass-snapshot');
        picture.setAttribute('aria-hidden','true');
        const c=document.createElement('canvas');
        // 已降级为纯模糊的大面积背景不需要逐像素处理。保留文字和图标的原始精度。
        const ratio=filter.includes('url(')?1:Math.min(1,Math.sqrt(720000/(w*h)));
        c.width=Math.ceil(w*ratio);
        c.height=Math.ceil(h*ratio);
        c.style.width='calc(100% + '+extraX+'px)';
        c.style.height='calc(100% + '+extraY+'px)';
        c.style.left=-left+'px';
        c.style.top=-top+'px';
        picture.append(c);
        // Chromium 的文档内 2D 上下文可直接引用原库已加载的滤镜。
        // 各区域错峰绘制，页面更新优先。重用一个临时画布并在完成后释放像素。
        e.append(picture);
        try{
          scratch.width=c.width;
          scratch.height=c.height;
          brush.setTransform(c.width/w,0,0,c.height/h,0,0);
          brush.drawImage(wallpaper,x,y,width,height);
          const painter=c.getContext('2d');
          painter.filter=ratio===1 ? filter :
            filter.replace(/blur\(([\d.]+)px\)/g,(_,n)=>'blur('+Number(n)*ratio+'px)');
          painter.drawImage(scratch,0,0);
          dismiss(e);
          e.classList.remove('glass-live');
          cache.set(e,{picture,key});
        }catch{
          picture.remove();
          dismiss(e);
          e.classList.add('glass-live');
        }finally{scratch.width=1;scratch.height=1;}
      }
      if(pending.length)frame=requestAnimationFrame(paintNext);
    }
    root.classList.add('cached-glass');
    listen(reducedGlass,'change',refresh);
    listen(contrast,'change',refresh);
    listen(window,'resize',()=>schedule(155));
    listen($('#workspace'),'scroll',()=>schedule(100));
    listen(document,'visibilitychange',refresh);
    // 不能用 listen 绑定自身的 abort。该信号会在事件派发前先移除自己的监听器。
    events.signal.addEventListener('abort',()=>{
      layout.disconnect();
      optics.disconnect();
      if(wallpaper)wallpaper.onload=wallpaper.onerror=null;
      clearTimeout(timer);
      cancelAnimationFrame(frame);
      for(const e of cache.keys())dismiss(e);
      pending=[];
      watched=[];
      wallpaper=prepared=null;
      root.classList.remove('cached-glass');
    },{once:true});
    refresh();
    function warm(){
      if (!allowed() || prepared || !wallpaper)return;
      prepared=new Image();
      prepared.decoding='async';
      prepared.src=night?'daylight.png':'midnight.png';
      const pendingImage=prepared;
      prepared.decode().catch(()=>{if(prepared===pendingImage)prepared=null;});
    }
    return {refresh,warm};
  }
  let restLens;
  function light() {
    if (!matchMedia('(pointer: fine)').matches) return;
    const hero=$('.hero'), lens=$('.floating-lens');
    let x=0,y=0,dx=0,dy=0,frame=0,last=0,point;
    function clear() {
      cancelAnimationFrame(frame);
      frame=last=x=y=dx=dy=0;
      point=null;
      lens.style.removeProperty('--dx');
      lens.style.removeProperty('--dy');
    }
    function schedule() {
      if (!frame)frame=requestAnimationFrame(paint);
    }
    function paint(time) {
      frame=0;
      if (!smooth() || prefs.solid || document.hidden || current) return clear();
      if(point){
        const r=hero.getBoundingClientRect();
        if(!r.width || !r.height)return clear();
        dx=((point.x-r.left)/r.width-.5)*23;
        dy=((point.y-r.top)/r.height-.5)*15;
        point=null;
      }
      // 用实际经过的时间平滑位移。合并一帧内的输入，不截断到整像素，也不反复启动 CSS 过渡。
      const dt=last ? Math.min(40,Math.max(1,time-last)) : 9;
      const amount=1-Math.exp(-dt/56);
      last=time;
      x+=(dx-x)*amount;
      y+=(dy-y)*amount;
      const settled=Math.abs(dx-x)+Math.abs(dy-y)<.036;
      if(settled){
        last=0;
        if(!dx&&!dy)return clear();
        x=dx;y=dy;
      }
      lens.style.setProperty('--dx',x.toFixed(2)+'px');
      lens.style.setProperty('--dy',y.toFixed(2)+'px');
      if(!settled)schedule();
    }
    listen(hero,'pointermove',e=>{
      if(e.pointerType!=='mouse'||!smooth()||prefs.solid)return;
      point={x:e.clientX,y:e.clientY};
      schedule();
    });
    listen(hero,'pointerleave',()=>{
      point=null;
      dx=dy=0;
      if(x||y)schedule();
    });
    listen(hero,'pointercancel',clear);
    listen(document,'visibilitychange',()=>{if(document.hidden)clear();});
    events.signal.addEventListener('abort',clear,{once:true});
    restLens=clear;
  }
  let resetTouch;
  // 小面积高光只跟随当前指针。整张表单不加滤镜，也不逐帧读取布局。
  function tactile() {
    const pick=e=>e.target.closest?.('.sheet-button,.section-tab,.nav-link,#collapse,#night,.preset-list button');
    let activeBtn,last,shine,point,frame,held;
    function stop(){
      clearLight();
      held?.cancel();held=activeBtn=null;
    }
    resetTouch=stop;
    const released=new WeakMap();
    function clearLight(){
      if(frame)cancelAnimationFrame(frame);
      frame=0;point=null;last=null;shine?.remove();shine=null;
    }
    function illuminate(){
      frame=0;
      if(!last?.isConnected||!point||prefs.solid||!smooth())return clearLight();
      const r=point.bounds;
      if(!r.width || !r.height)return clearLight();
      const x=Math.min(r.width,Math.max(0,point.x-r.left));
      const y=Math.min(r.height,Math.max(0,point.y-r.top));
      if(!shine){
        shine=el('i','surface-light');
        shine.setAttribute('aria-hidden','true');
        last.append(shine);
      }
      shine.style.transform='translate3d('+(x-50)+'px,'+(y-31)+'px,0)';
    }
    listen(document,'pointermove',e=>{
      if(!smooth()||prefs.solid||e.pointerType!=='mouse')return;
      const next=pick(e);
      if(next!==last) { clearLight(); last=next; }
      if(!last||last.disabled)return;
      point={x:e.clientX,y:e.clientY,bounds:point?.bounds||last.getBoundingClientRect()};
      if(!frame)frame=requestAnimationFrame(illuminate);
    });
    listen(window,'resize',clearLight);
    document.addEventListener('scroll',clearLight,{capture:true,passive:true,signal:events.signal});
    listen(document,'pointerout',e=>{if(last && !last.contains(e.relatedTarget))clearLight();});
    function release(){
      if(!activeBtn)return;
      const node=activeBtn;
      const start=getComputedStyle(node).transform;
      held?.cancel();
      held=activeBtn=null;
      if(smooth()&&node.isConnected)released.set(node,play(node,[
        {transform:start},{transform:'scale(1.027,.998)',offset:.56},{transform:'none'}
      ],285,'cubic-bezier(.23,.8,.32,1)'));
    }
    listen(document,'pointerdown',e=>{
      if(!smooth()||!e.isPrimary||e.button!==0)return;
      const node=pick(e);
      if(!node||node.disabled)return;
      release();
      released.get(node)?.cancel();
      activeBtn=node;
      held=play(node,[{transform:'none'},{transform:'scale(.95,.92)'}],105);
      held.effect.updateTiming({fill:'forwards'});
    });
    for(const key of ['pointercancel','pointerup','blur'])listen(window,key,release);
    listen(document,'visibilitychange',stop);
    events.signal.addEventListener('abort',stop,{once:true});
  }

  function matchCharacter(status) {
    const mood=status.busy || status.running && !status.ready?'working':
      status.ready && (!status.bridgeConnected || !status.wechatConnected)?'preferences':status.running?'working':'jingjing';
    const crop=$('.portrait .crop');
    if(crop.dataset.mood===mood)return;
    crop.dataset.mood=mood;
    const current=$('.jingjing:not(.previous)',crop);
    const src=mood==='jingjing'?'jingjing.png':mood+'.webp';
    if(current?.getAttribute('src')===src)return;
    const next=el('img','jingjing');
    next.src=src;next.alt='鲸鲸';next.draggable=false;
    next.decode().then(()=>{
      if(crop.dataset.mood!==mood||events.signal.aborted)return;
      crop.querySelectorAll('.previous').forEach(e=>e.remove());
      current?.classList.add('previous');
      crop.append(next);
      if(!smooth()||!active||$('#home').hidden) {current?.remove();return;}
      if(current){
        const leave=play(current,[{opacity:1},{opacity:0,transform:'translate3d(0,10px,0)'}],140);
        leave.finished.then(()=>current.remove(),()=>current.remove());
      }
      play(next,[{opacity:0,transform:'translate3d(0,10px,0) scale(.98)'},
        {opacity:1,transform:'none'}],275);
    }).catch(()=>{if(crop.dataset.mood===mood)delete crop.dataset.mood;});
  }

  function bind() {
    tactile();
    backdrop=cacheBackdrop();
    light();
    unsub.push(sdk.events.on('runtime.changed', value => {
      const changed = runtime.running !== value.running || runtime.ready !== value.ready ||
        runtime.bridgeConnected !== value.bridgeConnected || runtime.wechatConnected !== value.wechatConnected;
      ++runtimeVersion;
      renderRuntime(value);
      if (active && changed && ['status','bridge','diagnostics'].includes(page)) readPage();
    }));
    unsub.push(sdk.events.on('navigation.changed', state => {
      const target=state?.page;
      const pending=sent.get(target);
      sent.delete(target);
      if (pending!==undefined && now()-pending<1800) return;
      if (known(target) && target!==page) navigate(target,'','host');
    }));
    listen(window,'whale:features.search',find);
    if (capabilities.storage) unsub.push(sdk.events.on('storage.changed',onStorage));
    listen(document,'click',click);
    listen(document,'keydown',keypress);
    listen($('#query'),'input',filterPages);
    listen($('#results'),'pointermove',e=>{
      const item = e.target.closest('.result');
      if (item && item.getAttribute('aria-selected') !== 'true') choose(Number(item.dataset.result));
    });
    listen(window,'pagehide',stop);
    listen(reduced,'change',()=>{settleMotion();syncStyle();syncDialogs();});
    listen(opaqueDialogs,'change',syncDialogs);
    listen(mobile,'change',narrow);
    listen(mini,'change',narrow);
    listen(document,'visibilitychange',() => {
      root.classList.toggle('paused',document.hidden);
      if (document.hidden) clearTimeout(nextPoll);
      else {
        clock();
        if (['status','bridge','diagnostics'].includes(page)) readPage();
      }
    });
    for (const dialog of $$('dialog')) listen(dialog,'click',e=>{
      if (e.target !== dialog) return;
      const r = dialog.getBoundingClientRect();
      if (e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom) {
        if (dialog.id === 'workshop') controls.close();
        else dialog.close();
      }
    });
    styler = new ResizeObserver(() => alignCursor());
    styler.observe($('#nav'));
    styler.observe($('.nav-link'));
  }
  async function start() {
    try {
      app = await sdk.ready();
      const [s,initialNav,caps] = await Promise.all([
        sdk.runtime.getStatus(), sdk.navigation.getCurrent(), sdk.capabilities.get()
      ]);
      if (typeof s?.running !== 'boolean' || !caps) throw new Error('Missing startup snapshot');
      capabilities = caps;
      makeNav();
      renderRuntime(s);
      narrow();
      drawPage('status',true);
      bind();
      // 候选阶段只绘制已获得的运行快照，所有业务请求和交互在激活后开启。
      await sdk.theme.ready(sdk.theme.presented ? {deferPresentation:true}:{});
      if (events.signal.aborted) return;
      // 预加载阶段不允许业务写入，实际激活后再决定哪些写入动作可用。
      try { capabilities = await sdk.capabilities.get() || caps; } catch { capabilities = caps; }
      if (events.signal.aborted) return;
      if (!capabilities.featuresEmbed || !capabilities.pageModels || !sdk.pages?.describe) throw new Error('FEATURES_REQUIRED');
      const [catalog,fields,nav]=await Promise.all([
        sdk.features.list(),capabilities.settingsFields ? sdk.settings.fields().catch(()=>[]) : [],
        sdk.navigation.getCurrent().catch(()=>initialNav)
      ]);
      features=[local,...catalog.filter(f=>known(f.page))];
      featureMap=new Map(features.map(f=>[f.id,f]));
      if (keys.some(k=>!features.some(f=>f.page===k))) throw new Error('INCOMPLETE_CATALOG');
      active=true;
      controls=window.createWhaleControls({
        sdk,$,el,icon,button,toast,hint,label,caps:capabilities,features,fields,
        getStatus:()=>runtime,update:()=>{ if(active){readPage(true,true);handle?.refresh();} }
      });
      desk=window.createWhaleWorkspace({sdk,el,button,icon,toast,controls,fields,style:featureStyle,
        issue:featureIssue,app,play,smooth,open:openFeature,caps:capabilities,
        changed:session=>{handle=session;}});
      defaultLinks.forEach((key,i)=>{
        const op=controls.actions.get(key);
        if (op && !op.available) defaultLinks[i]=op.page;
      });
      renderFavorites();

      $('#power').hidden = !capabilities.runtimeControl;
      $('#shell').inert = false;
      $('#startup').hidden = true;
      ticker = setInterval(() => { if (!document.hidden && !current && page==='status') clock(); },1000);
      await Promise.all(Object.keys(prefs).map(readPref));
      syncDialogs();
      if (capabilities.featuresToolbar && !mobile.matches) {
        root.classList.add('integrated');
        try { toolbar = await sdk.features.toolbar('#systemBar',featureStyle()); }
        catch { root.classList.remove('integrated'); }
      }
      await navigate(known(nav?.page) ? nav.page : 'status','','first');
      // 激活前控件位置还未确定。等宿主工具栏、偏好和首屏到位后再生成位移图。
      requestAnimationFrame(()=>{
        if (events.signal.aborted)return;
        window.LiquidGlass?.init(window.LiquidGlassConfig);
        sdk.theme.presented?.().catch(()=>{});
        // 第二张壁纸只在初始控件就绪后解码，首次换色不再等待读取大图。
        const warm=()=>{if(!events.signal.aborted && !prefs.solid)backdrop?.warm();};
        if(window.requestIdleCallback)requestIdleCallback(warm,{timeout:1800});
        else setTimeout(warm,950);
      });
    } catch (error) {
      stop();
      $('#shell').inert = true;
      $('#startup').hidden = false;
      $('#startup').textContent = error.message==='FEATURES_REQUIRED' ?
        '请使用支持页面自绘的鲸鲸 4.10 Windows 配套启动器。' : '未能加载功能目录，请重启鲸鲸或用安全模式恢复内置外观。';
    }
  }
  // 本地预览可在首个微任务就返回 SDK 快照，必须先完成 defer 脚本的解析。
  if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',start,{once:true});
  else start();
})();
