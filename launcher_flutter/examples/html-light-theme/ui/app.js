function setupThemeReminders() {
  const find = id => document.querySelector(`#${id}`);
  const list = find('reminder-list');
  if (!list) return async () => {};
  const notice = find('reminder-notice');
  const showError = error => { notice.textContent = `提醒操作未完成（${error.code || 'ERROR'}）。输入已保留，可重试。`; };
  async function refresh() {
    try {
      const items = await whale.reminders.list({limit: 20});
      list.replaceChildren(...items.map(item => {
        const row = document.createElement('li');
        const label = document.createElement('span');
        label.textContent = `${item.text || '提醒'} · ${item.chatId || ''} · ${item.status || ''}`;
        row.append(label);
        if (!['cancelled', 'sent', 'failed'].includes(item.status)) {
          const cancel = document.createElement('button');
          cancel.textContent = '取消提醒';
          cancel.addEventListener('click', () => action(cancel, async () => {
            await whale.reminders.cancel(item.id);
            await refresh();
          }));
          row.append(cancel);
        }
        return row;
      }));
      notice.textContent = items.length ? `已读取 ${items.length} 条提醒。` : '暂无提醒。';
    } catch (error) { showError(error); }
  }
  async function action(button, operation) {
    button.disabled = true;
    try { await operation(); } catch (error) { showError(error); }
    finally { button.disabled = false; }
  }
  find('refresh-reminders').addEventListener('click', event => action(event.currentTarget, refresh));
  find('create-reminder').addEventListener('click', event => action(event.currentTarget, async () => {
    const chatId = find('reminder-chat').value.trim();
    const text = find('reminder-text').value.trim();
    const dueAt = new Date(find('reminder-at').value).getTime();
    if (!chatId || !text || !Number.isFinite(dueAt) || dueAt <= Date.now()) {
      throw {code: 'INVALID_PARAMS'};
    }
    await whale.reminders.create({chatId, text, dueAt, chatType: find('reminder-type').value});
    find('reminder-text').value = '';
    await refresh();
  }));
  return refresh;
}
const refreshThemeReminders = setupThemeReminders();

(() => {
  const $ = id => document.querySelector(`#${id}`);
  const notice = $('notice');
  const reportError = error => {
    notice.classList.add('error');
    notice.textContent = `操作未完成（${error.code || 'ERROR'}）。可使用窗口中的原生恢复入口。`;
  };
  const run = async (button, action, success) => {
    button.disabled = true;
    try {
      await action();
      notice.classList.remove('error');
      notice.textContent = success;
    } catch (error) { reportError(error); }
    finally { button.disabled = false; }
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
    button.addEventListener('click', () => run(button,
      () => whale.navigation.openNative(button.dataset.page), '已打开原生页面。'));
  }
  async function loadPersonas() {
    const select = $('persona-list');
    try {
      const presets = await whale.persona.list();
      select.replaceChildren(...presets.map(item => {
        const option = document.createElement('option');
        option.value = item.id;
        option.textContent = item.name;
        return option;
      }));
      if (!presets.length) select.add(new Option('没有可用预设', ''));
    } catch (error) {
      select.replaceChildren(new Option(`不可用（${error.code || 'ERROR'}）`, ''));
    }
  }
  async function loadAppearance() {
    try {
      const settings = await whale.settings.get();
      $('appearance-state').textContent = settings.theme === 'dark' ? '当前：深色' : '当前：浅色';
      $('toggle-appearance').dataset.theme = settings.theme;
    } catch (error) {
      $('appearance-state').textContent = `不可用（${error.code || 'ERROR'}）`;
      $('toggle-appearance').disabled = true;
    }
  }
  $('start-runtime').addEventListener('click', event => run(event.currentTarget,
    () => whale.runtime.start(), '已请求启动内核。'));
  $('stop-runtime').addEventListener('click', event => run(event.currentTarget,
    () => whale.runtime.stop(), '已请求停止内核。'));
  for (const [id, operation, label] of [
    ['minimize-window', 'minimize', '窗口已最小化。'],
    ['maximize-window', 'maximize', '窗口已最大化。'],
    ['restore-window', 'restore', '窗口已还原。'],
  ]) {
    $(id).addEventListener('click', event => run(event.currentTarget,
      () => whale.window[operation](), label));
  }
  $('toggle-appearance').addEventListener('click', event => {
    const button = event.currentTarget;
    return run(button, async () => {
      const theme = button.dataset.theme === 'dark' ? 'light' : 'dark';
      const settings = await whale.settings.update({theme});
      $('appearance-state').textContent = settings.theme === 'dark' ? '当前：深色' : '当前：浅色';
      button.dataset.theme = settings.theme;
    }, '外观设置已更新。');
  });
  $('select-persona').addEventListener('click', event => run(event.currentTarget,
    () => whale.persona.select($('persona-list').value), '已请求应用人设预设。'));
  $('save-display-name').addEventListener('click', event => run(event.currentTarget,
    () => whale.storage.set('displayName', $('display-name').value.trim()), '已保存到当前主题。'));

  async function loadDisplayPreferences() {
    try {
      const compact = await whale.storage.get('compactStatus');
      document.body.classList.toggle('compact-status', compact === true);
      const density = await whale.storage.get('rowDensity');
      document.documentElement.style.setProperty('--row-density',
        typeof density === 'number' && Number.isFinite(density) ? String(Math.min(1.3, Math.max(0.7, density))) : '1');
    } catch (error) {
      $('display-name').placeholder = `存储不可用：${error.code || 'ERROR'}`;
    }
  }

  async function start() {
    const app = await whale.ready();
    $('version').textContent = `鲸鲸 ${app.version} · SDK ${app.sdkVersion}`;
    render(await whale.runtime.getStatus());
    whale.events.on('runtime.changed', render);
    whale.events.on('settings.changed', settings => {
      $('appearance-state').textContent = settings.theme === 'dark' ? '当前：深色' : '当前：浅色';
      $('toggle-appearance').dataset.theme = settings.theme;
    });
    whale.events.on('storage.changed', change => {
      if (change.operation === 'clear' || [change.key, ...(change.keys || [])]
          .some(key => ['compactStatus', 'rowDensity'].includes(key))) {
        void loadDisplayPreferences();
      }
    });
    try {
      const savedName = await whale.storage.get('displayName');
      if (typeof savedName === 'string') $('display-name').value = savedName;
    } catch (error) { $('display-name').placeholder = `存储不可用：${error.code || 'ERROR'}`; }
    await loadDisplayPreferences();
    await Promise.all([loadPersonas(), loadAppearance()]);
    notice.textContent = '已连接宿主。每次业务写入都由原生宿主确认。';
    await whale.theme.ready();
    await refreshThemeReminders();
  }
  start().catch(reportError);
})();
