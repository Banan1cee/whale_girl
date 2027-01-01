/// <reference path="../.whale-dev/whale.d.ts" />
'use strict';

// 先改这里。entry 是当前分区，model 是宿主返回的数据，run 处理实际命令。
function render({entry, model, run}) {
  document.querySelector('h1').textContent = entry.label;
  const actions = document.querySelector('#actions');
  actions.replaceChildren();
  for (const command of model.actions) {
    const button = document.createElement('button');
    button.textContent = command.label;
    button.disabled = !command.enabled;
    button.addEventListener('click', () => run(command));
    actions.append(button);
  }
}

function status(value) {
  const label = document.querySelector('#status');
  if (value.busy) label.textContent = value.operation === 'stopping' ? '正在停止' : '正在启动';
  else if (value.startupIssue) label.textContent = '启动受阻，请查看运行诊断';
  else if (value.ready) label.textContent = value.wechatConnected ? '微信已连接' : '内核已就绪';
  else label.textContent = value.running ? '等待内核就绪' : '尚未启动';
}

window.startWhaleTheme({render, status}).catch(() => {
  document.querySelector('#notice').textContent = '启动器未能连接，请在外观与主题中恢复原生外观。';
});
