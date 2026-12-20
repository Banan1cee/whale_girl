(() => {
  const $ = id => document.querySelector(`#${id}`);
  const notice = $('notice');
  const reportError = error => {
    notice.classList.add('error');
    notice.textContent = `宿主通信失败（${error.code || 'ERROR'}）。请使用窗口中的原生恢复入口。`;
  };
  function render(status) {
    for (const [id, value, yes, no] of [
      ['running', status.running, '运行中', '未启动'],
      ['ready', status.ready, '已就绪', '未就绪'],
      ['bridge', status.bridgeConnected, '已连接', '未连接'],
      ['wechat', status.wechatConnected, '已连接', '未连接'],
      ['busy', status.busy, '处理中', '空闲'],
    ]) {
      $(id).textContent = value ? yes : no;
      $(id).classList.toggle('good', value && id !== 'busy');
    }
    $('uptime').textContent = `${Math.max(0, Math.floor(status.uptimeSeconds || 0))} 秒`;
  }
  for (const button of document.querySelectorAll('[data-page]')) {
    button.addEventListener('click', async () => {
      button.disabled = true;
      try {await whale.navigation.openNative(button.dataset.page);}
      catch (error) {reportError(error);}
      finally {button.disabled = false;}
    });
  }
  async function start() {
    const app = await whale.ready();
    $('version').textContent = `鲸鲸 ${app.version} · SDK ${app.sdkVersion}`;
    render(await whale.runtime.getStatus());
    whale.events.on('runtime.changed', render);
    notice.textContent = '已连接宿主。业务操作可从顶部导航进入原生页面。';
    await whale.theme.ready();
  }
  start().catch(reportError);
})();
