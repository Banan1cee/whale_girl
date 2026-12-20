const statusLabel = document.querySelector('#runtime-label');
const versionLabel = document.querySelector('#app-version');
const pill = document.querySelector('.pill');

function renderRuntime(status) {
  statusLabel.textContent = status.running ? '鲸鲸内核运行中' : '鲸鲸内核未启动';
  pill.classList.toggle('ready', status.ready === true);
}

async function start() {
  const app = await whale.ready();
  versionLabel.textContent = `鲸鲸 ${app.version} · SDK ${app.sdkVersion}`;
  renderRuntime(await whale.runtime.getStatus());
  whale.events.on('runtime.changed', renderRuntime);
}

document.querySelector('#open-settings').addEventListener('click', async () => {
  await whale.navigation.openNative('settings');
});

start().catch((error) => {
  statusLabel.textContent = `主题 SDK 暂不可用 (${error.code || 'ERROR'})`;
});
