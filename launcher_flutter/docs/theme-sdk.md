# HTML 主题 SDK

当前 SDK 为 1.0.0 的基础只读接口。宿主在页面脚本执行前注入 `window.whale`，主题包不需要携带 SDK 文件。SDK 可用于 schema 1 的 HTML surface，也可用于 schema 2 的完整 HTML 布局。schema 2 包格式和当前宿主保留的顶栏、恢复按钮见 [主题包协议](theme-packages.md)。

```javascript
async function main() {
  const app = await whale.ready();
  const status = await whale.runtime.getStatus();
  document.querySelector('#version').textContent = app.version;
  document.querySelector('#status').textContent = status.running ? '运行中' : '已停止';
  document.querySelector('#settings').onclick = () =>
    whale.navigation.openNative('settings');
}
main().catch(error => console.error(error.code));
```

| 接口 | 返回或行为 |
| --- | --- |
| `whale.ready()` | 等待平台通信就绪，返回应用信息 |
| `whale.app.getInfo()` | `version`、`sdkVersion`、`platform` |
| `whale.runtime.getStatus()` | `running`、`ready`、`bridgeConnected`、`wechatConnected`、`uptimeSeconds`、`busy` |
| `whale.capabilities.get()` | 当前已实现能力的布尔值 |
| `whale.navigation.openNative(page)` | 打开指定的原生业务页面 |
| `whale.events.on('runtime.changed', callback)` | 订阅运行状态，返回取消订阅函数 |
| `whale.events.off('runtime.changed', callback)` | 取消指定回调 |

```javascript
const unsubscribe = whale.events.on('runtime.changed', status => {
  document.querySelector('#status').textContent = status.running ? '运行中' : '已停止';
});
// 页面组件卸载时调用，避免在同一文档内重复注册。
// unsubscribe();
```

宿主在文档完成加载后发送首次状态，之后只推送变化。较晚注册的订阅者可以用 `getStatus()` 主动获取当前快照。事件字段与 `getStatus()` 相同，不携带配置及日志正文。重复注册同一函数仅保留一份，回调拿到只读快照。回调抛错不会中断其他回调。重载、加载失败和销毁时宿主解除监听，主题失效时停止推送。

页面名沿用 `status`、`persona`、`stickers`、`voice`、`moments`、`reminders`、`bridge`、`diagnostics`、`plugins`、`settings`。打开原生页面后，该页面在本次主题会话内使用原生实现，切换主题后清除这个覆盖。宿主导航仍然保留。

完整主题示例位于 [`examples/html-full-theme`](../examples/html-full-theme)。HTML 用普通相对路径加载 CSS 和 SVG，清单中的 `ui.script` 由宿主加载完成后执行，不应在 HTML 中重复引用同一脚本。点击“打开设置”通过 SDK 显示 Flutter 原生设置页，宿主顶栏的恢复入口始终可用。主题入口、脚本或主文档加载失败时 shell 会自动显示原生设置页。文档及清单脚本在 5 秒内未完成加载也会触发恢复；此计时不代表主题业务界面已完成初始化，当前尚未实现应用就绪握手和原子切换。主题应用时会先刷新启动器中有未保存改动的表单。

每次调用返回 Promise，等待超过 5 秒后拒绝并返回 `THEME_TIMEOUT`。其他错误码包括 `INVALID_REQUEST`、`INVALID_PARAMS`、`METHOD_NOT_ALLOWED`、`THEME_INACTIVE`。过期主题不能调用宿主。调用超时后，不会在平台迟到就绪时再补发请求。

SDK 不返回配置、凭据、聊天、人设内容、微信账号和窗口标题，也不提供启停进程或修改设置的接口。主题只获得固定的状态字段和原生导航。HTML 动态壁纸继续不注入宿主通信通道。网络及文件隔离策略保持生效。

HTML 入口位于 `ui/index.html` 时，`style.css`、`js/app.js` 等相对资源按 `ui/` 解析。资源仍必须位于已安装主题目录中。

当前验证包括 Dart 通信契约测试、JavaScript SDK 执行测试、路径测试、schema 2 主题安装/重启读取及壳层恢复组件测试。Windows、Linux、macOS 原生 WebView 的通信时序、输入法、资源加载和安装环境仍需实机验收。
