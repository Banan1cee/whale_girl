# 统一主题包协议

鲸鲸 Flutter 启动器使用 `whale-plugin/1` 清单分发主题。主题清单声明 `kind: "theme"`、`runtime: "theme-runtime"` 和 `entry: "theme.json"`，不写数字 `level`。ZIP 只能包含 `plugin.json`、`theme.json` 与主题入口声明的资源；未声明文件、路径越界、符号链接及缺失文件都会被拒绝。

## 4.10 全局弹窗

在 `theme.json` 根部写 `dialog`。仅调整弹窗的配色包可以省略 `ui`。完整主题和局部主题还可在激活后使用 `whale.dialogs`。配置可覆盖边框、渐变、遮罩、排版、输入框、菜单、操作按钮和动效。用 `variants` 区分业务，用 `byTitle` 定位通用确认框，用 `actions` 单独定制一颗按钮。切换主题后，运行时覆盖随原主题一起卸载。参见[配置和回调示例](theme-self-draw.md#全局弹窗)。

## 统一结构

在「外观与主题」选择原生外观、随程序提供的完整主题或已下载主题。使用主题包时不继承原生背景、透明度、文字光晕和自定义颜色。切回原生后，原设置仍在。完整主题可通过顶栏状态菜单里的「恢复与管理主题」进入原生管理页。

Windows 内置的「鲸鲸 · 玻璃构成」直接读取 `examples/whalehaus/` 中的独立主题资源。打包时由 `pubspec.yaml` 收录，运行时从 Flutter 资源清单读取，复用主题包校验与就绪握手。宿主在选择记录中用 `bundledId` 区分内置来源，用 `pluginId` 和包摘要标识下载来源。主题作者无需在清单里声明来源。插件目录里的同名包不能替换内置资源。

从 4.10.0 起，可以在「插件市场 → 本地安装」中选择以下文件。

| 选择的文件 | 效果 |
| --- | --- |
| 单个 `.html` 或 `.htm` | 动态壁纸，可使用内联脚本和样式，保留原生页面，不注入主题 SDK。按文件名识别更新，重名时先确认。 |
| 单个 `.json` | Schema 1 独立配色、字体、间距和 `ui.chrome` 样式。须有 `id` 和 `name`，不含外部文件或额外权限。 |
| `.zip` | 多文件壁纸、局部页面或完整工作台。根目录放两份清单，资源按清单路径存放。 |

单文件导入只读取所选文件。独立 HTML 上限 2 MiB，独立 JSON 上限 64 KiB。需访问 SDK、引用其他文件或替换原生页面时使用 ZIP。只导入可信来源的文件。导入后在「外观与主题」中选择启用，主题本身无需再次授权。

## 通用 HTML 和 WebView2

默认使用 `"engine": "html"`。Windows 通过 WebView2 拦截请求，Linux 和 macOS 的 WebKit 适配使用每个视图独立的自定义协议。三端都按包内相对路径读取已校验的内存快照，不开启本地 HTTP 服务，不提供安装目录访问。Linux、macOS 的原生渲染和模块加载仍需分别实机验证。

若作品必须依赖 WebView2，可在完整布局的 `ui.engine` 或局部页面的 `ui.surfaces[].engine` 显式声明 `"webview2"`，并将 `compatibility.platforms` 设为 `["windows"]`。其他平台在应用前给出兼容性提示，保留原界面。嵌入业务编辑区仍受专用能力限制。

完整、局部和壁纸主题可在 `ui.assets` 共用资源。清单路径从包根目录开始，HTML 相对链接从入口文件所在目录解析。入口脚本交给 `ui.script`、单页 `script` 或 `background.script` 加载一次，无需再列入 `assets`。多个局部页面可以复用一份入口或脚本。只含动态壁纸时也可以使用 `"ui": {"assets": ["ui/style.css", "ui/sky.svg"]}`。

所有主题使用 `schema: 1`。通过 `type` 和 `ui.layout` 声明轻量、局部或完整 HTML 布局。协议不会分成不同代际，主题自己的 `version` 用于发布更新。

轻量和局部主题支持颜色、字体、布局 token、壁纸和页面 surface。surface 可替换一个或多个原生页面，未覆盖的页面继续由 Flutter 绘制。HTML 页面入口可加载同一包内的 CSS、脚本和图片，并可使用主题 SDK 提供的接口。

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

## 完整 HTML 界面

Windows 4.10.0 在完整 HTML 布局下支持 `features.embed`、`features.invoke`、`settings.fields.read` 和 `settings.fields.write`。操作和字段权限都依赖 `features.embed`。使用嵌入编辑区请声明 SDK `^1.1.0` 与平台 `windows`，详见[主题功能区指南](../../docs/主题功能区.md)。

完整主题用一个 HTML 文档绘制启动器内容区。Flutter 仍提供系统窗口顶栏，主题可通过 SDK 请求切换到原生业务页。候选主题先预加载，在脚本完成首屏数据和事件初始化后调用 `whale.theme.ready()`，宿主才保存并激活它；加载或初始化失败时保留旧主题。主题入口、脚本或 WebView 主文档加载失败时自动切回原生设置页；插件市场仅管理主题包插件的启用和停用，仅主题页提供“返回主题界面”入口。完整布局不能同时声明局部页面 surfaces，且要求显式声明 HTML 引擎与原生回退。

```json
{
  "schema": 1,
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

Schema 1 可选字段：`type` 可为 `light`、`partial` 或 `full`；`compatibility` 可声明 SDK 版本范围及 `windows`、`linux`、`macos` 平台；`permissions` 使用宿主白名单；`settings` 可提供最多 50 项布尔或数字设置定义。桌面启动器的“外观与主题”页会按定义生成控件，保存到当前主题隔离存储；HTML 主题从相同 key 调用 `whale.storage.get/set`。设置不会写入鲸鲸业务配置或其它主题空间。打包校验会拒绝未知权限、不支持的平台声明、重复或非法设置项。主题作者仍需在三端运行环境实测声明的平台。

`entry` 使用 `.html` 或 `.htm`，宿主单独执行的 `script` 使用 `.js`。`ui.assets` 最多列出 50 个额外资源，支持 CSS、JS、MJS、PNG、JPEG、WebP、GIF、SVG、ICO、AVIF、WOFF、WOFF2、TTF 和 OTF。图片与字体的实际解码能力取决于运行环境。交互页还可以通过 [SDK](theme-sdk.md) 读取 HTML、HTM、JSON、TXT。文本文件必须是 UTF-8，JSON 必须能解析。扩展格式、指定 WebView2 或在局部页面和壁纸中使用共享清单时，`plugin.json` 的 `minAppVersion` 至少为 `4.10.0`。

HTML 入口、脚本和一般资源每项最多 2 MiB，SDK 读取的每个文本片段最多 256 KiB，原生背景图片最多 5 MiB。ZIP 与解压后的文件总量各不超过 16 MiB，ZIP 最多 62 个条目。文件路径使用英文字母、数字、点、短横线、下划线和正斜线。禁止绝对路径、反斜线、上级目录、重复声明、链接和未声明文件。可包含已声明文件的父目录记录。WebView 继续禁止外网连接和页面内任意导航。

SDK 接口、事件和状态字段见 [主题 SDK](theme-sdk.md)。HTML 完整布局仍由 Flutter 宿主保留系统窗口操作和异常自动恢复能力。主题包详情显示兼容范围、权限和调色板信息；安装更新保留前一版本资源并提供恢复操作。实际 WebView 文件占用和跨平台安装环境仍需客户端验收。

## 验证范围

Flutter 单元/组件测试覆盖协议校验、主题包安装与重启读取、壳层自动恢复与切换入口范围及 JS SDK 契约。当前 Windows 源码验证不能替代 Linux/macOS 原生 WebView、输入法与安装包实测；完整跨平台发布验收仍待完成。

## 已安装主题的预览图

可在 `theme.json` 顶层填写 `"preview": "ui/cover.png"`。完整 HTML 主题需同时把该文件加入 `ui.assets` 并放入 ZIP。也可以引用已声明的 `background.image`。仅填写路径不会自动打包图片。可用格式为 PNG、JPEG、WebP 和 GIF。

安装后，「外观与主题」和插件详情页读取本地包中的图片。未声明图片时仍展示配色、平台和权限。

## HTML 顶栏

在入口 HTML 的 body 中加入一个静态模板。完整主题和局部主题共用同一条顶栏。局部主题按 surfaces 声明顺序使用第一个含模板的 HTML 页面，切换页面不会移动按钮。

```html
<template id="whale-topbar" style="background:#081410;color:#EFFBF6">
  <span data-slot="brand">潮汐工作台</span>
  <button data-slot="power" style="background:#75E0C1;color:#081410;border-radius:16px">启动</button>
  <button data-slot="stop" style="background:#AC3041;color:#FFFFFF">停止</button>
</template>
```

宿主加载时读取模板直接子元素的 data-slot 和行内 style，由 Flutter 在固定位置绘制。模板顺序、遗漏和多余元素不改变组件清单。外部 CSS、脚本、事件属性和布局声明不控制顶栏。修改后重新加载主题。

- 从左到右为 `logo`、`brand`、`version`、`status`、`announcement`、`theme`、`settings`、`restart` 和电源键。`theme` 切换内置外观的深浅色，主题包继续使用自己的配色。电源键根据运行状态使用 `power` 或 `stop`，两者共用一个位置。
- 支持不透明的六位十六进制 `background`、`background-color`、`color`，组件圆角 `border-radius` 为 0–18px。对比度不足时宿主自动选择黑色或白色前景。
- `brand`、`restart`、`power`、`stop` 可填不超过 30 个 UTF-16 码元的纯文字，过长显示省略号。窗口宽度小于 1120 个逻辑像素时，隐藏版本号，缩短状态文字，重启和电源键只显示图标。版本、状态、操作图标和提示由宿主提供。
- 旧版 ui.chrome.topBar 的 style、height、showStatus、showVersion、actions 仍接受合法配置，但不再改变布局。未提供模板时沿用宿主配色和品牌配置。
