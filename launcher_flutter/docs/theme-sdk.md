# HTML 主题 SDK

[自绘主题指南](theme-self-draw.md)包含 `pages.describe/execute`、`pages.fields/update`、页面事务、局部编辑器、首屏交接、缩略图和性能诊断。可用 `node scripts/theme-dev.js init my-desk selfdraw` 从不依赖原生表单布局的示例开始。

Windows 4.10.0 的 SDK 为 1.1.0。完整 HTML 主题可使用 `whale.features` 接入当前功能区、操作菜单、搜索、系统工具栏与字段编辑，详见[主题功能区指南](../../docs/主题功能区.md)。精确声明 1.0.0 的旧主题仍可使用原接口。

宿主在页面脚本执行前注入 `window.whale`，主题包不需要携带 SDK 文件。主题可读取固定应用和运行状态、订阅状态变化、导航到原生页面；声明相应权限后，可调用主题独立存储、有限外观设置、运行控制、人设预设、提醒和桌面窗口接口。schema 1 包格式、权限和切换握手见 [主题包协议](theme-packages.md) 与 [异步接口说明](theme-sdk-operations.md)。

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

| 接口 | 权限与返回/行为 |
| --- | --- |
| `whale.ready()` | 等待平台通信就绪，返回应用信息 |
| `whale.app.getInfo()` | `version`、`sdkVersion`、`platform` |
| `whale.theme.ready()` | 首屏初始化完成后确认候选主题可显示 |
| `whale.capabilities.get()` | 当前已实现能力的布尔值，字段以 [`whale.d.ts`](whale.d.ts) 为准 |
| `whale.runtime.getStatus()` | `running`、`ready`、`bridgeConnected`、`wechatConnected`、`uptimeSeconds`、`busy`，以及可选的 `operation` 和 `startupIssue` |
| `whale.runtime.start/stop/restart()` | 需 `runtime.control`；按原版控制运行状态，等待上限 60 秒 |
| `whale.navigation.getCurrent()` | 返回 `{page}` 宿主当前选中页 |
| `whale.navigation.navigate(page)` | 切换主题页面，保留主题呈现方式 |
| `whale.features.list/bind/mount/toolbar/open` | `features.embed` 提供可放入主题的原有控件和布局绑定 |
| `whale.features.actions/menu/invoke/run` | 列出可用操作，执行时还需 `features.invoke` 并由用户触发 |
| `whale.settings.fields/openField` | `features.embed` 提供字段目录与定位 |
| `whale.settings.readFields/updateFields` | `settings.fields.read` / `settings.fields.write` 仅限声明 direct 的数值和开关 |
| `whale.navigation.openNative(page)` | 打开指定的原生业务页面 |
| `whale.persona.list()` / `select(id)` | 需 `persona.read` / `persona.write`；读取预设 id/name 并按原版选择预设 |
| `whale.persona.presets.list()` / `create(name, expectedSourcePreset)` / `rename(id, name)` / `delete(id)` | 需 `persona.presets.read` / `persona.presets.write`；删除前核对，另存会切换来源，来源冲突返回 `PERSONA_CONFLICT` |
| `whale.persona.get()` / `update(patch, expectedSourcePreset)` | 需独立 `persona.content.read` / `persona.content.write`；有限正文参数，保存前核对来源预设 |
| `whale.settings.get()` / `update(patch)` | 需 `settings.read` / `settings.write`；只涉及 `theme`、`monet`、`textHalo`、`backdropOpacity`、`surfaceOpacity`，按原版保存 |
| `whale.storage.get/set/remove/clear` | 需 `storage`；读写当前主题隔离的 JSON 偏好，整文件上限 64 KiB |
| `whale.reminders.list({limit?})` | 需 `reminders.read`；最多 100 条精简提醒（含会话标识、正文、到期时间、状态） |
| `whale.reminders.create({chatId, text, dueAt, chatType?})` / `cancel(id)` | 需 `reminders.write`；创建前核对内容，取消前确认 |
| `whale.reminders.getSettings()` / `updateSettings(patch)` | 需 `reminders.settings.read` / `reminders.settings.write`；仅 enabled、maxPerDay、quietAfterMinutes，按原版保存 |
| `whale.voice.providers()` / `models(provider)` / `voices(provider, model)` | 需 `voice.read`；服务商、模型、音色逻辑选项，不返回密钥、设备路径或 Profile |
| `whale.voice.getStatus()` / `getSettings()` / `update(patch)` | 读取需 `voice.read`，更新需 `voice.write` 并由用户触发；有限开关、概率、超时、语速与经核验的服务商/模型/音色 |
| `whale.moments.getSettings()` / `update(patch)` | 需 `moments.read` / `moments.write`；有限发表设置，按原版保存，不直接发表 |
| `whale.moments.list({limit?})` | 需独立 `moments.content.read`；已有快照中的 id/text/time/author，limit 1–100，不触发读取任务、不返回图片路径 |
| `whale.bridge.getStatus()` / `restart()` | 需 `bridge.read` / `bridge.control`；固定连接状态，直接调用原版重启，不返回账号、窗口标题或 PID |
| `whale.stickers.getStatus()` / `list({limit?, category?})` | 需 `stickers.read`；返回分类、逻辑条目及有限标签 |
| `whale.stickers.rescan()` | 需 `stickers.write`；按用户操作重扫已配置目录，不发送图片 |
| `whale.diagnostics.summary()` | 需 `diagnostics.read`；返回固定状态、计数与有限桥接状态 |
| `whale.plugins.list({limit?})` | 需 `plugins.read`；返回已安装插件和主题的精简信息 |
| `whale.window.minimize/maximize/restore()` | 需 `window`；执行受限窗口操作 |
| `whale.events.on/off(name, callback)` | 支持 `runtime.changed`、`settings.changed`、`storage.changed`、`navigation.changed` 和 `plugins.changed`。`on` 返回取消订阅函数 |

```javascript
const unsubscribe = whale.events.on('runtime.changed', status => {
  const label = document.querySelector('#status');
  if (status.busy) label.textContent = status.operation === 'stopping' ? '正在停止' : '正在启动';
  else if (status.startupIssue) label.textContent = '启动受阻，请查看运行诊断';
  else label.textContent = status.ready ? '内核已就绪' : status.running ? '等待内核就绪' : '尚未启动';
});
// 页面组件卸载时调用，避免在同一文档内重复注册。
// unsubscribe();
```

启动进度与失败原因见[启动反馈示例](theme-self-draw.md#展示启动进度)。`status.activity` 的摘要可包含 `recentCount`，`status.usage` 可返回最近一次调用的 `promptTokens`、`completionTokens`、`cacheHitTokens`。`status.host` 按主机能力提供 `phoneReady`、`autoStart` 和 `displayControl`。没有测量值的字段可以省略。

宿主在文档完成加载后发送首次运行状态和有权限读取的外观设置，之后只推送变化。较晚注册的订阅者可以分别调用 `runtime.getStatus()` 与 `settings.get()` 获取当前快照。运行状态事件不携带配置及日志正文。`storage.changed` 只包含递增序号、操作类型和可选键名，不包含值。主题可在事件后调用 `storage.get(key)` 读取自己的最新值。重复注册同一函数仅保留一份，回调拿到只读快照。回调抛错不会中断其他回调。重载、加载失败和销毁时宿主解除监听，主题失效时停止推送。

4.10.0 起，声明 `plugins.read` 的可见主题在完成就绪握手后可收到 `plugins.changed`。事件只携带当前启动器会话内的 `{revision}`，不含路径、插件设置或授权内容。安装、更新、授权、停用和卸载后可重新调用 `whale.plugins.list()` 获取当前列表。启动和重新显示时可能收到最近的序号，连续的变化可能合并。首次进入页面也应主动读取列表，退出时取消订阅。

页面名沿用 `status`、`persona`、`stickers`、`voice`、`moments`、`reminders`、`bridge`、`diagnostics`、`plugins`、`themes`、`settings`。打开原生页面后，该页面在本次主题会话内使用原生实现，切换主题后清除这个覆盖。宿主导航仍然保留。`navigation.navigate(page)` 只改变宿主选中页，并保持目标页使用主题；局部主题会移除该页已有的原生覆盖。完整主题保持同一 HTML 文档，由主题监听 `navigation.changed` 后自行切换面板。`getCurrent()` 可在候选初始化期间读取，`navigate()` 必须在激活后调用；接口不维护 HTML 路由历史，也不恢复任意 DOM 草稿。

```js
const renderPage = ({page}) => showPanel(page);
renderPage(await whale.navigation.getCurrent());
const stopNavigation = whale.events.on('navigation.changed', renderPage);
remindersTab.onclick = () => whale.navigation.navigate('reminders');
// 组件卸载后 stopNavigation();
```

完整主题示例使用 [Whalehaus 2.4.0](../examples/whalehaus)。HTML 用相对路径加载样式、资源和模块，清单中的 `ui.script` 由宿主加载完成后执行，不应在 HTML 中重复引用同一脚本。候选完整主题先预加载，待 `whale.theme.ready()` 后再保存并激活。主题入口、脚本、主文档或就绪超时失败时保留旧主题。启动时若上次主题未能完成就绪握手，宿主进入原生安全模式。

每次调用返回 Promise；默认等待上限为 5 秒；运行控制、设置/人设/提醒规则写入、人设选择与预设管理、提醒创建/取消、表情重扫及语音目录查询为 60 秒。超时后不会补发请求。常见错误码包括 `INVALID_REQUEST`、`INVALID_PARAMS`、`METHOD_NOT_ALLOWED`、`THEME_INACTIVE`、`PERMISSION_DENIED`、`BUSY`、`THEME_TIMEOUT`、`UNSUPPORTED_PLATFORM`、`PERSONA_CONFLICT`，以及 `BUSINESS_OPERATION_FAILED`、`PERSONA_OPERATION_FAILED`、`VOICE_OPERATION_FAILED`、`MOMENTS_OPERATION_FAILED`、`REMINDERS_OPERATION_FAILED`、`BRIDGE_OPERATION_FAILED`、`STICKERS_OPERATION_FAILED`、`DIAGNOSTICS_OPERATION_FAILED`、`PLUGINS_OPERATION_FAILED`、`STORAGE_FAILED` 等领域错误。过期主题不能调用宿主。

Windows 4.10 配套版中，选择主题后直接使用清单声明的能力。无需逐项授权。调用写入、窗口操作或页面命令时，从用户的点击或键盘操作直接发起。一次输入对应一次请求，批量保存使用字段补丁。预加载、后台页面、过期页面和定时任务不能代替用户操作，遇到 `USER_ACTION_REQUIRED` 等待用户再次操作，不自动重试。已选中的有效条目会直接调用原版按钮，缺少目标时宿主提供选择器。删除、取消提醒、重启内核、覆盖未保存的人设及安装功能插件仍保留原版的业务确认。新建定时提醒会核对收件人、内容和发送时间。

SDK 不返回凭据、聊天记录或窗口标题；人设与朋友圈正文分别需要独立内容读取权限，默认接口不开放。默认运行状态不包含微信账号；声明 `reminders.read` 后可读取精简提醒中的会话标识、提醒正文、时间和状态。外观设置只允许固定字段，主题存储仅访问自身命名空间；所有可变更业务操作都需声明能力，操作确认沿用对应业务流程。HTML 动态壁纸继续不注入宿主通信通道。网络及文件隔离策略保持生效。

HTML 入口位于 `ui/index.html` 时，`style.css`、`js/app.js` 等相对资源按 `ui/` 解析。文件必须在主题包内声明。

### 读取包内文本（4.10.0 起）

交互页面可在首屏就绪前后读取 `ui.assets` 列出的 UTF-8 HTML、HTM、TXT 或 JSON，路径相对于包根目录且区分大小写。每个文件上限 256 KiB。SDK 返回已校验的快照，未声明文件返回 `ASSET_NOT_FOUND`。此操作无需额外权限，不提供磁盘、网络或其他主题的访问能力。动态壁纸没有 SDK。

```js
const palette = await whale.assets.readJson('ui/palette.json');
const template = await whale.assets.readText('ui/card.html');
```

模块可通过 `import('./main.mjs')` 引入。将模块及其依赖逐项列入 `ui.assets`。页面的 `connect-src` 为 `'none'`，请使用本地模块加载。也可以直接在 HTML 中写入以下标签。

```html
<script type="module" src="main.mjs"></script>
```

当前验证包括 Dart 通信契约测试、JavaScript SDK 执行测试、路径测试、schema 1 主题安装/重启读取及壳层恢复组件测试。Windows、Linux、macOS 原生 WebView 的通信时序、输入法、资源加载和安装环境仍需实机验收。

## 4.10 弹窗接口

在交互页激活后检查 `dialogs` 和 `dialogStyle` 能力。调用 `whale.dialogs.confirm`、`prompt`、`alert`、`choice` 直接获取本次弹窗结果。用 `configure` 切换本主题的会话外观，`get` 获取生效配置，`defaults` 读取包内默认值，`decorate` 复用到 HTML 弹层。声明式配色包只需 `theme.json.dialog`。详细用法和覆盖次序见[全局弹窗](theme-self-draw.md#全局弹窗)。

## 自定义动效与原生表单

Windows 主题动效配套版在 SDK 1.1 上扩展了 `features.embed`。先检测方法，不能只按版本号判断。作者自己选择 DOM 结构、状态管理以及 CSS、Web Animations 或随包动画库。自绘组件直接在 HTML 里动，调用 `settings.fields()` 筛选 `direct` 数值和开关，用 `readFields` 读取、`updateFields` 只提交变更。需要相应字段读写权限。敏感项和复杂业务保留原生编辑及确认，不能用截图或假按钮替代。

原生表单使用稳定的空槽。先完成页面布局，再准备控件。以下函数返回面板句柄，换页前等待旧句柄的 `dispose()` 完成，若保存失败则保留当前界面。连续点击应串行切换，用递增序号淘汰旧请求。

```js
async function attach(slot, id, stillCurrent) {
  const api = whale.features
  const base = {flat: true, still: matchMedia('(prefers-reduced-motion: reduce)').matches}
  if (!api.prepare) return api.mount(slot, id, base)
  const progress = [0, 0.58, 0.86, 0.98, 1]
  const motion = {
    ms: 280,
    frames: progress.map(t => [0, .06 * (1-t), 1, t]),
    reflow: progress
  }
  const pending = await api.prepare(slot, id, {...base, motion})
  return pending.commit(stillCurrent)
}
```

- `prepare` 先布局，期间不可交互。用一次 `commit(() => ticket === latest)` 或 `cancel()` 结束。提交前让出两次网页绘制机会，后台或超时会降级，这不保证显示器已经刷新。过期请求返回 `FEATURE_CANCELLED`，不用显示故障提示。
- 轨迹只发一次。时长为 0–1500 的整数毫秒，2–32 个等间距样本依次为横移、纵移、缩放、透明度。位移相对面板宽高，范围各为 −1 到 1，缩放 0.5–1.5，透明度 0–1。末帧必须为 `[0,0,1,1]`。静态主题传 `still:true`。工具栏不接受轨迹。
- 侧栏收展一次性设置最终布局。可选 `reflow` 与样本等长，值域 0–1，首尾为 0、1。宿主按该进度插值两次布局。装饰在旁边单独做变换，避免每帧修改槽位或祖先几何。
- 可见面板可短时 `await panel.update({frozen:true})`，在 `finally` 里解除冻结。宿主尽可能缓存画面，暂停交互，不向网页返回像素。不要跨权限确认或长时间冻结。
- 验收时在切页前启动 `const sample = whale.features.profile?.(2000)`，操作完成后再等待结果。250–3000 毫秒内只允许一个采样。对照网页帧间隔、Flutter 构建和光栅耗时的 P95 及样本数。没有样本不能判定流畅。浏览器预览返回 `mock:true`，只可用于调试时序，实际交付还要测配套客户端的连续点击、弹窗、输入、缩放、减少动态效果和恢复原生。

## 启动动画和首屏交接

Windows 4.10 配套版支持独立的启动动画。进入「外观与主题 → 启动动画」选择，下次启动生效。市场只管理文件。只加载已选中且摘要匹配的本地包。包更新后需要重新选择，卸载、校验失败及安全模式均回退。初始化先完成时不等待插件，也不设置最短播放时长。

使用 `type: "partial"`，权限数组为空，`ui.surfaces` 只包含一项 `{"page":"startup","engine":"html","entry":"ui/index.html","mode":"replace"}`。页面不可混用其他页面、壁纸和 chrome。启动期间没有业务桥接权限，不依赖点击、联网、读配置或业务加载回调。用本地 HTML、CSS 动画和随包脚本，尊重减少动态效果。宿主决定何时移除页面。用时间驱动动画，即使被任意截断也应完整可读。

完整主题可将权限激活与首屏绘制分开。先初始化背景与布局，再执行以下流程。没有等待原生控件的主题仍可直接使用 `whale.theme.ready()`。

```js
const deferred = typeof whale.theme.presented === 'function'
await whale.theme.ready(deferred ? {deferPresentation:true} : {})
await renderFirstPage() // 作者自己的初始化逻辑，勿等待后台轮询
if (deferred) await whale.theme.presented()
```

切换时宿主尽可能保留上一帧，等新界面可见再淡出。信号迟到有超时保护，不能用来无限期遮挡用户界面。

自绘脚本可调用 `const cancel = whale.features.animate?.(t => draw(t), {ms:360, fps:120})`。进度范围 0–1。整数目标帧率 30–480，默认上限 480。取消时调用 `cancel?.()`。支持系统减少动态效果和 `still:true`。按浏览器时钟抽样，落后时跳过旧样本，不能承诺设备最低帧率。CSS、Web Animations 和原生合成仍由各自的显示时钟调度。

创建独立示例用 `node scripts/theme-dev.js init glass-orbit startup`。

### 启动页媒体

示例使用本地静音 MP4，解码失败时换用 GIF，最后保留矢量标识。将图片、GIF、MP4 或 WebM 列入 `ui.assets`，例如 `["ui/orbit.mp4","ui/orbit.gif"]`。单个资源不超过 2 MiB。相对路径以 HTML 所在目录为起点。只允许离线包内资源，视频播放取决于系统解码器，进入工作台无需等待播放结束。减少动态效果时禁用媒体。按需选择下面的标签。

```html
<video muted autoplay loop playsinline src="orbit.mp4"></video>
<img src="orbit.gif" alt="">
```

启动页可监听 `window` 的 `whale:startup` 事件，读取 `window.whaleStartupStep`。阶段 0、1、2、3 分别为准备工作台、加载主题、连接本地服务、绘制工作台。先读取当前阶段再监听变更。阶段编号不代表精确的剩余时长。
