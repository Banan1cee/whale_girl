# 统一主题包协议

鲸鲸 Flutter 启动器使用 `whale-plugin/1` 清单分发主题。主题清单声明 `kind: "theme"`、`runtime: "theme-runtime"` 和 `entry: "theme.json"`，不写数字 `level`。ZIP 只能包含 `plugin.json`、`theme.json` 与主题入口声明的资源；未声明文件、路径越界、符号链接及缺失文件都会被拒绝。

## Schema 1：现有主题

Schema 1 保持颜色、字体、布局 token、壁纸和页面 surface 的既有格式。surface 可替换一个或多个原生页面，未覆盖的页面继续由 Flutter 绘制。HTML 页面入口可加载同一包内的 CSS、脚本和图片，且获得主题 SDK 的只读状态与原生页面导航接口。

```json
{
  "schema": 1,
  "id": "my-theme",
  "name": "我的主题",
  "ui": {
    "surfaces": [
      { "pages": ["status"], "engine": "html", "entry": "ui/status.html", "mode": "replace" }
    ]
  }
}
```

## Schema 2：完整 HTML 界面

完整主题用一个 HTML 文档绘制启动器内容区。Flutter 仍提供系统窗口顶栏与独立的“打开原生界面”恢复入口，主题可通过 SDK 请求切换到原生业务页。主题入口、脚本或 WebView 主文档加载失败时自动切回原生设置页；原生页也提供“返回主题界面”入口。此版本不允许混合声明 schema 1 surfaces，且要求显式声明 HTML 引擎与原生回退。

```json
{
  "schema": 2,
  "id": "my-full-theme",
  "name": "我的完整主题",
  "ui": {
    "layout": "full",
    "engine": "html",
    "entry": "ui/index.html",
    "script": "ui/app.js",
    "fallback": "native",
    "assets": ["ui/style.css", "ui/logo.svg"]
  }
}
```

`entry` 必须是 HTML 文件；可选的 `script` 必须是 JS 文件。`assets` 是最多 50 个额外资源的显式清单，支持 CSS、JS、常见图片和字体文件。所有资源单项不超过 2 MiB，ZIP 不超过 16 MiB 且最多 62 个条目。CSS、JS、SVG 以 UTF-8 校验。资源路径相对主题安装目录，禁止绝对路径、反斜线、`..`、重复声明、链接和未声明文件。WebView CSP 与包目录限制仍然生效；HTML/JS 由主题作者提供，用户应用前需确认信任该主题。

SDK 接口、事件和状态字段见 [主题 SDK](theme-sdk.md)。HTML 完整布局仍由 Flutter 宿主保留系统窗口操作和原生恢复控件；当前完整布局协议还未实现计划书中的主题权限申请、主题存储、配置写操作、预加载原子切换及异常自动回滚。

## 验证范围

Flutter 单元/组件测试覆盖协议校验、主题包安装与重启读取、壳层恢复入口及 JS SDK 契约。当前 Windows 源码验证不能替代 Linux/macOS 原生 WebView、输入法与安装包实测；完整跨平台发布验收仍待完成。
