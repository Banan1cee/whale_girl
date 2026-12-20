# 统一主题包协议

Flutter 启动器的主题是 `whale-plugin/1` 中独立的 `kind: "theme"` 类型，不属于数字等级。旧 `level: 0` 和 `level: 1 + theme-runtime` 清单不再接受；无需为旧客户端提供兼容层。插件市场当前没有已发布的 0 级主题包，因此无现存包需要迁移。

## 清单与包

主题清单使用 `entry: "theme.json"`、`runtime: "theme-runtime"`，不得写 `level`、`provides`、`calls` 非空、`settingsSchema` 或 `dataAccess`。ZIP 根目录含 `plugin.json`、`theme.json` 及其声明的 `background/`、`ui/` 资源。未声明、路径越界、符号链接或额外根文件均拒绝。

主题入口支持颜色 token、字体、间距、圆角、对话框、静态/动态壁纸，以及覆盖页面内容的 UI surfaces。页面名为 `status`、`persona`、`stickers`、`voice`、`moments`、`reminders`、`bridge`、`diagnostics`、`plugins`、`settings`；`pages: ["*"]` 可覆盖全部页面。shell 导航和确认控件仍由宿主掌管，不允许主题移除安全门。

```json
{
  "schema": 1, "id": "my-theme", "name": "我的主题",
  "background": {"html": "background/wallpaper.html", "script": "background/wallpaper.js"},
  "ui": {"surfaces": [{"pages": ["*"], "engine": "html", "entry": "ui/page.html", "mode": "replace"}]}
}
```

`background` 可用 `image` 或 `html` 二选一，也可为动态 HTML 壁纸指定 `script`。HTML/JS 在隔离 WebView 中运行：宿主注入 CSP（禁用网络连接、远程内容、表单、iframe 和对象），外部导航被阻断，`file://` 页面跨文件读取关闭，文件请求仅限主题安装目录；壁纸不注入宿主通信通道，HTML 页面仅提供固定的只读状态与原生导航 SDK，接口范围见 `theme-sdk.md`。动态壁纸应使用包内动画/脚本，不支持联网取数。HTML/JS 是可执行内容，市场只做静态解析，绝不执行候选代码；安装和启用前须由用户明确确认。

## 资源限制

- `theme.json` ≤64 KiB；单个 UI 资源 ≤2 MiB，Widget JSON ≤512 KiB。
- 壁纸图片 ≤5 MiB；单资源 ≤2 MiB（壁纸图片例外）；ZIP ≤16 MiB，最多 62 个资源。
- 壁纸图片接受 PNG/JPEG/WebP/GIF；HTML、JS、CSS 必须 UTF-8。
- 所有资源路径为相对路径，禁止 `..`、绝对路径、反斜线、链接及未声明文件。

## 页面引擎

`widget` 使用声明式安全 Flutter Widget；`dart` 由受限 Flutter evaluator 编译；`html` 使用 WebView。`replace` 替换页面主体，`overlay` 在主体上叠加；顶栏、侧栏、导航、底栏和危险操作确认由宿主控制，但主题 token 与全局壁纸作用于整套启动器。

验证：`test/launcher_theme_html_test.dart`、`test/launcher_theme_package_test.dart`、`test/launcher_theme_surface_test.dart`、`test/plugin_market_service_test.dart`。
