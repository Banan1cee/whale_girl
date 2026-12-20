# HTML 主题 SDK

当前 SDK 为 1.0.0 的基础只读接口。宿主在页面脚本执行前注入 `window.whale`，主题包不需要携带 SDK 文件。此阶段沿用主题协议 schema 1 的 HTML surface，尚未实现 `docs/主题.md` 中的 schema 2、完整布局及写操作授权。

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

页面名沿用 `status`、`persona`、`stickers`、`voice`、`moments`、`reminders`、`bridge`、`diagnostics`、`plugins`、`settings`。打开原生页面后，该页面在本次主题会话内使用原生实现，切换主题后清除这个覆盖。宿主导航仍然保留。

每次调用返回 Promise，等待超过 5 秒后拒绝并返回 `THEME_TIMEOUT`。其他错误码包括 `INVALID_REQUEST`、`INVALID_PARAMS`、`METHOD_NOT_ALLOWED`、`THEME_INACTIVE`。过期主题不能调用宿主。调用超时后，不会在平台迟到就绪时再补发请求。

SDK 不返回配置、凭据、聊天、人设内容、微信账号和窗口标题，也不提供启停进程或修改设置的接口。主题只获得固定的状态字段和原生导航。HTML 动态壁纸继续不注入宿主通信通道。网络及文件隔离策略保持生效。

HTML 入口位于 `ui/index.html` 时，`style.css`、`js/app.js` 等相对资源按 `ui/` 解析。资源仍必须位于已安装主题目录中。

当前验证包括 Dart 通信契约测试、JavaScript SDK 执行测试、路径测试和已有主题回归。Windows、Linux、macOS 原生 WebView 的通信时序、输入法、资源加载和安装环境仍需实机验收。
