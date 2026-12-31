'use strict';

// 这里只解释 SDK 给出的状态。没有消息或心跳记录时，不猜测在线情况。
{
  const issues = {
    updateRequired: ['需要先更新鲸鲸', '打开设置检查版本，完成更新后再启动。', '检查更新', 'settings.system'],
    otherWindow: ['另一个窗口正在管理鲸鲸', '请在原窗口启动，或关闭它后在这里重试。'],
    incomplete: ['缺少启动文件', '请从完整的鲸鲸安装目录启动。若文件已丢失，请重新安装。'],
    memory: ['记忆还没准备好', '请在服务与迁移中检查旧版记忆的转换状态，保留原文件和备份。', '服务与迁移', 'settings.advanced.runtime'],
    blocked: ['启动条件尚未满足', '查看启动日志，核对本机是否已有其他内核运行。', '查看日志', 'diagnostics.logs'],
    timeout: ['启动等待超时', '内核没有按时就绪。可以重试，或在日志中查看启动过程。'],
    pipe: ['本地连接未建立', '可以在环境检查中改用本机端口重试。仅在可信电脑上使用此选项。'],
    exited: ['内核在启动时退出了', '请检查安装目录是否完整，或打开日志查看退出原因。'],
    unverified: ['未能确认内核归属', '检查是否有其他窗口正在运行鲸鲸，再重新连接。'],
    bridge: ['微信桥接启动失败', '内核已经就绪。请在微信连接页检查桥接和登录状态。', '检查连接', 'bridge.accounts'],
    failed: ['鲸鲸未能启动', '请检查安装目录和运行日志，处理后可以再次启动。']
  };

  function describe(s) {
    const problem = issues[s.startupIssue];
    if (s.operation === 'stopping') {
      return {tone:'busy', title:'正在停止鲸鲸', hint:'正在关闭微信桥接和内核，请稍候。'};
    }
    if (s.busy) {
      if (s.ready) return {tone:'busy', title:'正在连接微信', hint:'内核已就绪，正在等待桥接响应。'};
      return {tone:'busy', title:s.running?'正在等待内核就绪':'正在启动鲸鲸',
        hint:s.running?'内核进程已启动，正在初始化服务。':'正在准备运行环境，请稍候。'};
    }
    if (problem) {
      const [title,hint,action,target]=problem;
      return {tone:'issue', title, hint, action:action || (s.startupIssue==='pipe'?null:'重试启动'),target};
    }
    if (!s.running) return {tone:'idle',title:'鲸鲸尚未启动',
      hint:'启动后会自动检查内核、微信桥接和登录状态。',action:'启动鲸鲸'};
    if (!s.ready) return {tone:'wait',title:'内核尚未就绪',
      hint:'进程正在运行。若长时间没有变化，请检查启动日志。',action:'查看日志',target:'diagnostics.logs'};
    if (!s.bridgeConnected) return {tone:'wait',title:'等待微信桥接',
      hint:'内核已就绪，尚未收到桥接的连接信号。',action:'检查连接',target:'bridge.accounts'};
    if (!s.wechatConnected) return {tone:'wait',title:'等待微信登录',
      hint:'请在电脑上打开微信并登录，鲸鲸会自动更新连接状态。',action:'检查连接',target:'bridge.accounts'};
    return {tone:'ok',title:'鲸鲸已连接微信',hint:'内核、桥接和微信均已连接。'};
  }

  function heartbeat(seconds) {
    if (!Number.isFinite(seconds) || seconds < 0) return '';
    if (seconds < 2) return '刚刚收到心跳';
    if (seconds < 60) return '上次心跳在 '+Math.floor(seconds)+' 秒前';
    if (seconds < 3600) return '上次心跳在 '+Math.floor(seconds/60)+' 分钟前';
    return '上次心跳在 '+Math.floor(seconds/3600)+' 小时前';
  }

  function usage({body, data, indicators, muted}) {
    if (!data.diagnostics?.ready || !data.diagnostics.counters) {
      body.append(muted('内核就绪后，这里会显示本次运行的消息统计。'));
      return;
    }
    indicators(body,data.diagnostics.counters,[
      ['received','收到'],['replied','已回复'],['sent','已发出'],['failed','发送失败']
    ]);
  }

  function mount(ctx) {
    const {id, state, body, el, act, icon, data, sdk, open, getStatus, runRuntime, caps} = ctx;
    const title=el('h3','runtime-title');
    const hint=el('p','runtime-hint');
    const copy=el('div','runtime-copy',title,hint);
    copy.setAttribute('role','status');
    copy.setAttribute('aria-atomic','true');
    const action=act('',async()=>{
      const view=describe(getStatus());
      if(!view.action)return;
      if(view.target) return open(view.target);
      await runRuntime('start');
    },'major runtime-start');
    const emblem=el('div','runtime-emblem',icon('diagnostics'));
    const hero=el('div','runtime-lead',emblem,copy,action);
    const path=el('ol','runtime-path');
    path.setAttribute('aria-label','连接进度');
    const rows=[['chip','鲸鲸内核'],['bridge','微信桥接'],['chat','微信登录']].map(([symbol,label])=>{
      const value=el('span','runtime-state');
      const row=el('li','',el('span','runtime-symbol',icon(symbol)),
        el('div','runtime-copy',el('strong','',label),value));
      path.append(row);
      return {row,value};
    });
    const group=el('section','runtime-panel',hero,path);
    const beat=el('p','runtime-heartbeat');
    const report=el('p','runtime-hint');
    const reportBox=el('div','runtime-check',el('div','runtime-copy',
      el('h3','sheet-title','微信环境'),report,beat));
    const stats=el('div','runtime-stats');
    body.append(group,reportBox,stats);
    const set=(node,text)=>{if(node.textContent!==text)node.textContent=text;};
    const mark=(index,step,label)=>{
      const {row,value}=rows[index];
      row.dataset.state=step;
      set(value,label);
    };
    let fingerprint='',lastRead=Date.now(),reading=false;
    const retry=el('div','runtime-retry');
    retry.hidden=true;
    if(id==='diagnostics.checks')group.append(retry);
    async function updateRetry(s) {
      retry.hidden=true;
      if(id!=='diagnostics.checks' || s.startupIssue!=='pipe')return;
      try {
        // 启动前读取的操作列表通常没有启用端口重试。失败后以最新宿主判断为准。
        const model=await sdk.pages.describe(id);
        if(!state.active() || getStatus().startupIssue!=='pipe')return;
        const command=model.actions.find(item=>item.action==='loopback');
        if(!command?.enabled)return;
        state.model=model;
        retry.replaceChildren(state.actionButton(command));
        retry.hidden=false;
      } catch {
        if(state.active())set(hint,'请刷新环境检查，或在完整检查结果里查看连接方式。');
      }
    }
    let snapshot=data.diagnostics;
    function readings(s) {
      const bridge=snapshot?.bridge;
      const connected=s.bridgeConnected && snapshot?.bridgeConnected;
      const age=connected?heartbeat(bridge?.lastSeenSeconds):'';
      beat.hidden=!age;
      set(beat,age);
      let line='可先运行 UIA 自检，检查鲸鲸能否识别微信窗口。';
      if(s.ready && !connected)line='等待桥接连接后检测界面自动化和消息监听。';
      if(connected && bridge)line=[
        bridge.uiaReady?'界面自动化可用':'界面自动化尚未就绪',
        bridge.listenerReady?'消息监听中':'尚未开始监听'
      ].join('，')+'。';
      set(report,line);
      const show=!!(s.ready && snapshot?.ready && snapshot.counters);
      stats.hidden=!show;
      if(show) {
        const next=JSON.stringify(snapshot.counters);
        if(next!==stats.dataset.values){
          stats.dataset.values=next;
          stats.replaceChildren();
          usage({...ctx,body:stats,data:{diagnostics:snapshot}});
        }
      }
    }
    async function sync() {
      if(reading || !state.active() || !caps.diagnosticsRead)return;
      reading=true;
      lastRead=Date.now();
      try {
        snapshot=await sdk.diagnostics.summary();
        if(state.active())readings(getStatus());
      } catch {
        if(state.active())set(report,'暂时无法读取微信环境，请刷新后重试。');
      } finally { reading=false; }
    }
    function update(s) {
      const view=describe(s);
      const next=[view.tone,view.title,s.ready,s.running,s.bridgeConnected,s.wechatConnected].join('|');
      if(next===fingerprint) {
        if(s.ready && Date.now()-lastRead>=5000)sync();
        return;
      }
      const changed=!!fingerprint;
      fingerprint=next;
      group.dataset.phase=view.tone;
      set(title,view.title);
      set(hint,view.hint);
      action.hidden=!view.action || (!view.target && !caps.runtimeControl);
      action.disabled=!!s.busy;
      if(view.action)set(action,view.action);
      const stopping=s.operation==='stopping';
      const interrupted=view.tone==='issue'&&!s.ready;
      mark(0,s.ready?'ok':interrupted?'issue':s.busy||s.running?'busy':'idle',
        stopping?'正在停止':s.ready?'已就绪':interrupted?'启动受阻':s.running?'初始化中':s.busy?'启动中':'未启动');
      mark(1,s.bridgeConnected?'ok':s.startupIssue==='bridge'?'issue':s.ready?'wait':'idle',
        s.bridgeConnected?'已连接':s.startupIssue==='bridge'?'连接失败':s.ready?'待连接':'等待内核');
      mark(2,s.wechatConnected?'ok':s.bridgeConnected?'wait':'idle',
        s.wechatConnected?'已登录':s.bridgeConnected?'等待登录':'待检测');
      readings(s);
      updateRetry(s);
      if(changed)sync();
    }
    if(id==='diagnostics.checks') {
      const uia=state.model.actions.find(item=>item.action==='uia');
      if(uia)reportBox.append(state.actionButton(uia));
    } else {
      reportBox.append(act('环境检查',()=>open('diagnostics.checks')));
    }
    state.updateRuntime=update;
    update(getStatus());
  }

  window.WhaleRuntime = {describe, mount, usage};
}
