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

const statusLabel = document.querySelector('#runtime-label');
const versionLabel = document.querySelector('#app-version');
const pill = document.querySelector('.pill');
const $ = selector => document.querySelector(selector);
const notice = $('#notice');
function reportError(error) {
  notice.classList.add('error');
  notice.textContent = `操作未完成（${error.code || 'ERROR'}），可以打开原生设置继续。`;
}
async function run(button, action, message) {
  button.disabled = true;
  try {
    await action();
    notice.classList.remove('error');
    notice.textContent = message;
  } catch (error) { reportError(error); }
  finally { button.disabled = false; }
}
function renderRuntime(status) {
  statusLabel.textContent = status.running ? '鲸鲸内核运行中' : '鲸鲸内核未启动';
  pill.classList.toggle('ready', status.ready === true);
  $('#connection-state').textContent = `微信桥接：${status.bridgeConnected ? '已连接' : '未连接'} · 微信：${status.wechatConnected ? '已连接' : '未连接'}`;
}
function renderAppearance(settings) {
  $('#appearance-state').textContent = settings.theme === 'dark' ? '当前：深色' : '当前：浅色';
  $('#toggle-appearance').dataset.theme = settings.theme;
}
function renderNavigation({page}) {
  const supported = ['status', 'persona', 'reminders', 'bridge', 'settings'];
  const visible = supported.includes(page) ? page : 'status';
  for (const panel of document.querySelectorAll('[data-theme-section]')) {
    panel.hidden = !panel.dataset.themeSection.split(' ').includes(visible);
  }
  for (const button of document.querySelectorAll('[data-theme-page]')) {
    if (button.dataset.themePage === page) button.setAttribute('aria-current', 'page');
    else button.removeAttribute('aria-current');
  }
}
async function loadPersonas() {
  const select = $('#persona-list');
  const items = await whale.persona.list();
  select.replaceChildren(...items.map(item => {
    const option = document.createElement('option');
    option.value = item.id;
    option.textContent = item.name;
    return option;
  }));
  $('#select-persona').disabled = items.length === 0;
}
async function start() {
  const app = await whale.ready();
  versionLabel.textContent = `鲸鲸 ${app.version} · SDK ${app.sdkVersion}`;
  renderRuntime(await whale.runtime.getStatus());
  whale.events.on('runtime.changed', renderRuntime);
  whale.events.on('settings.changed', renderAppearance);
  whale.events.on('navigation.changed', renderNavigation);
  renderNavigation(await whale.navigation.getCurrent());
  // 可选业务读取失败仍应显示工作台，让用户保留原生恢复入口。
  await Promise.all([
    loadPersonas().catch(reportError),
    whale.settings.get().then(settings => {
      renderAppearance(settings);
      $('#toggle-appearance').disabled = false;
    }).catch(reportError),
  ]);
  await whale.theme.ready();
  await refreshThemeReminders();
  if (!notice.classList.contains('error')) notice.textContent = '工作台已就绪，业务写入由宿主确认。';
}
for (const button of document.querySelectorAll('[data-theme-page]')) {
  button.addEventListener('click', () => run(button,
    () => whale.navigation.navigate(button.dataset.themePage), '已切换工作台页面。'));
}
for (const button of document.querySelectorAll('[data-page]')) {
  button.addEventListener('click', () => run(button,
    () => whale.navigation.openNative(button.dataset.page), '已打开原生页面。'));
}
$('#open-settings').addEventListener('click', event => run(event.currentTarget,
  () => whale.navigation.openNative('settings'), '已打开原生设置。'));
$('#select-persona').addEventListener('click', event => run(event.currentTarget,
  () => whale.persona.select($('#persona-list').value), '已请求应用人设。'));
$('#toggle-appearance').addEventListener('click', event => run(event.currentTarget, async () => {
  const settings = await whale.settings.update({theme: event.currentTarget.dataset.theme === 'dark' ? 'light' : 'dark'});
  renderAppearance(settings);
}, '外观已更新。'));
start().catch(error => {
  statusLabel.textContent = `主题 SDK 暂不可用 (${error.code || 'ERROR'})`;
  reportError(error);
});
