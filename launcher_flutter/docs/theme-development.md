# 开发和打包 HTML 主题

完整示例 [鲸鲸 · 玻璃构成 2.4.0](../examples/whalehaus) 包含 33 个独立于 Dart 的主题文件。11 个页面分别放在 `ui/pages/`，保留 Liquid Glass for the Web 的许可。仅配套 Windows 4.10，使用 SDK 1.1 的自绘页面能力。调用前请检查 `capabilities.get()` 的 `pageModels`。

在仓库根目录运行以下命令，只需要 Node 22 或更新版本，无需安装 npm 依赖。

```sh
node scripts/theme-dev.js dialogs routes
node scripts/theme-dev.js dialogs button
node scripts/theme-dev.js locate launcher_flutter/examples/whalehaus diagnostics.checks
node scripts/theme-dev.js validate launcher_flutter/examples/whalehaus
node scripts/theme-dev.js pack launcher_flutter/examples/whalehaus artifacts/whalehaus-2.4.0.zip
node scripts/theme-dev.js serve launcher_flutter/examples/whalehaus 4173
```

原包 SHA-256 为 `74c1b7f313922c5a22b74074bd8097cdae940f83c936e2431450e081247592f5`。开发工具按包路径排序并固定 ZIP 日期，使用未改动的示例文件即可复现原包。另建自己的工程请运行 `node scripts/theme-dev.js init ../my-glass whalehaus`，新工程会使用新 ID。发布前请填写自己的名称、作者和版本，保留第三方许可。

输出目录需要预先存在。为避免覆盖已有主题包，打包工具拒绝覆盖已有文件。工具只打包声明的文件，README、浏览器预览文件和其他源码不会进入 ZIP。它检查资源路径、链接、文件存在性、重复声明、类型、UTF-8 和体积限制。宿主的导入校验仍是安装兼容性的最终判断，当前工具不代替完整 Flutter 协议校验。

## 自定义弹窗

在「外观与主题 → 玻璃与动效 → 自定义弹窗」可以调整边框、渐变、标题、正文和三类按钮，实时查看样例，分别保存浅色和深色偏好。要还原当前配色，点「恢复默认」后保存。「预览弹窗」使用当前排列，预览按钮不会修改配置。

作者可直接改示例的 `theme.json`，也可复用 `ui/dialog-studio.js` 和 `ui/dialog-studio.css`。前者定义包的默认外观，后两者实现用户编辑器。命令 `dialogs` 列出所有分组和范围，`validate` 和 `pack` 会检查键名、取值、嵌套与明暗配色。见[全局弹窗](theme-self-draw.md#全局弹窗)。

## 跨平台多文件主题

跨平台作品可从 `node scripts/theme-dev.js init ../my-skin full` 开始。完整主题和局部页面使用 `engine: "html"`，通过 `ui.assets` 声明依赖，在 HTML 里使用相对路径。单独执行的 `ui.script` 无需在 HTML 中再次引用。需要在运行时加载 HTML 片段和 JSON 时请使用 [主题 SDK](theme-sdk.md)，并在限制模块导入的运行环境中保留普通脚本入口。嵌入原生编辑区需要独立的平台能力，声明 `webview2` 会限制作品只在 Windows 运行。

## Windows 完整主题

要自己布局和绘制所有分区，先运行 `node scripts/theme-dev.js init my-desk selfdraw`。用 `node scripts/theme-dev.js list 写日记时间` 查找命令和字段，再用 `node scripts/theme-dev.js inspect reminders.diary` 检查权限和可执行路径。生成的 `.whale-dev/theme-self-draw.md` 包含[完整生命周期和自绘指南](theme-self-draw.md)。

需要嵌入原生表单时，从 `node scripts/theme-dev.js init ../my-skin workspace` 开始。模板内置可搜索的目录、系统栏、命令菜单和弹窗。使用生成目录下的 `.whale-dev/theme-dev.js serve` 启动模拟预览，功能区需要由本地工具合并共享脚本。详见[主题功能区指南](../../docs/主题功能区.md)。

## 浏览器预览

开发时可创建独立 preview.html，复制入口 HTML 的结构，在 body 末尾按顺序加载 [mock-sdk.js](../examples/theme-dev/mock-sdk.js) 和主题 app.js。模拟 SDK 提供应用与运行状态读取、事件模拟、首屏就绪、原生导航，以及内存版的运行控制、设置读写、人设选择、提醒列表与创建/取消和主题存储操作。运行控制、人设选择和设置更新会派发 `whale-preview:operation` 事件，主题可用 `whalePreview.onOperation()` 观察；模拟环境不会执行真实内核操作，也不模拟宿主全部的输入检查与写入失败。不要将预览脚本加入发布清单。

完成首屏初始化后调用 `await whale.theme.ready()` 通知宿主。浏览器模拟环境会立即确认该通知。

```html
<script src="../theme-dev/mock-sdk.js"></script>
<script src="ui/app.js"></script>
```

路径按 preview.html 所在位置调整。打开浏览器控制台可以模拟运行状态变化和观察原生页面请求。

```js
whalePreview.setRuntime({running: true, ready: true});
window.addEventListener('whale-preview:navigate', event => console.log(event.detail.page));
```

`serve` 只监听本机 127.0.0.1，自动注入模拟 SDK 和清单脚本，每秒检查声明文件内容变化并重新加载页面。源码不会被修改，停止服务器使用 Ctrl+C。开发服务器只提供声明的文件，README 不对外提供。当前使用整页刷新，组件状态不会保留。文件校验暂时失败时继续编辑修正，版本轮询恢复后会重新加载。

模拟环境不会启动内核、连接微信或编辑真实配置，桌面资源加载和平台行为仍需在鲸鲸内测试。

## 内置主题与下载包

Windows 内置主题与完整示例共用 `examples/whalehaus/`，保持原始插件目录结构。将主题清单目录和资源子目录列入 `pubspec.yaml` 后，宿主从 Flutter 资源清单发现主题。启动器校验清单、版本、资源和 SDK 兼容性，不把内置主题解压到用户目录。维护内置资源时需要重新构建启动器，并同步 Windows 构建缓存的输入与校验路径。

在完整主题里，`plugins.themes` 负责文件管理，`themes.installed` 的 `apply` 和 `restore` 负责切换与恢复原生外观。`startup` 单独切换启动动画，下次启动生效。已知目标时用公开编号，否则由宿主选择。内置版与下载版即使 ID 相同，配置和脚本也相互独立。

## 安装及发布

在鲸鲸的「插件市场」页选择「从本地安装…」导入主题 ZIP，检查主题信息并安装；随后在「外观与主题」页选择并应用该主题。初次应用前确认来源可信。用原生恢复入口验证发生错误后仍可管理主题。只有 HTML、CSS 和 JavaScript 的变更无需编译 Flutter。

鲸鲸仅使用 Schema 1。基础完整主题的最低版本可声明为 `minAppVersion: "4.9.0"`。使用 `workspace` 功能区、字段编辑等 SDK 1.1 能力时，需 Windows 4.10.0 或更高版本，清单相应声明 `minAppVersion: "4.10.0"`。主题应省略功能插件专用的 `provides` 和 `calls`。清单、资源、HTML 布局、SDK 权限与打包校验以本目录的 [主题包协议](theme-packages.md)、[主题 SDK](theme-sdk.md) 和 [SDK 操作说明](theme-sdk-operations.md) 为准；主题制作与投稿流程另见 WG-plugins 的 [主题作者指南](https://github.com/Muzi0336/WG-plugins/blob/main/scripts/skills/whale-plugin-author/references/authoring.md) 与 [投稿指南](https://github.com/Muzi0336/WG-plugins/blob/main/docs/submission.md)。

发布同一 ID 的更新需要提高主题版本号，保留 ZIP 与测试记录。开发时可以从本地重新导入同版本的 ZIP。主题页按完整包的 SHA-256 区分版本，脚本或图片变化也会提示「应用新版」。完整主题在后台试载，新页面调用 `whale.theme.ready()` 后才接替原界面。如果试载超时，原界面仍可用。

重启时只接受上次确认的包。已安装的版本发生变化时，启动器会核对留存的上一版及其资源。缺失或校验不符时使用内置外观。旧版启动器保存的主题选择没有摘要，首次通过完整校验时会补记。

桌面和手机端完成的安装、启停和卸载会更新已打开的市场和主题页。支持目录通知时，另一实例提交的包或授权变更也会在校验后同步。文件系统不支持通知时可手动刷新。请通过安装入口更新，直接放入 ZIP 不会自动解包、授权或运行主题。

## 生成可独立开发的主题工程

在仓库内只运行一次：

```sh
node scripts/theme-dev.js init ../my-html-theme full
```

目标目录名就是主题 ID，必须使用小写字母、数字和连字符，目录已存在时拒绝覆盖。可选择以下模板，全部使用 `schema: 1`：

| 参数 | 内容 | 最低宿主 |
|---|---|---|
| `workspace` | 功能区与字段搜索、命令菜单及宿主工具栏 | Windows 4.10.0 / SDK 1.1 |
| `minimal` | 最简完整 HTML 界面与 SDK 就绪流程 | 4.9.0 |
| [`dialog`](../examples/dialog-theme) | 仅改弹窗。运行 `node scripts/theme-dev.js init my-dialog dialog` 生成带五类预览的工程 | 4.10.0 |
| `color` | 纯颜色令牌，不含 HTML 或 JavaScript | 4.5.0 |
| `partial` | 状态页替换、设置页叠加，其余保留原生 | 4.5.0 |
| `full` | 潮汐工作台完整界面 | 4.9.0 |
| `light` | 极简白完整界面，名称表示视觉风格 | 4.9.0 |

工程包含声明资源、清单和 `.whale-dev` 本地工具，生成后不依赖鲸鲸仓库、Flutter 或 npm 安装：

```sh
cd ../my-html-theme
node .whale-dev/theme-dev.js serve . 4173
node .whale-dev/theme-dev.js validate .
node .whale-dev/theme-dev.js pack . ../my-html-theme.zip
```

工具目录不会进入主题 ZIP。独立工程的生成、预览 HTTP、校验及打包由 `theme-project-init.test.js` 覆盖；这证明工具可脱离仓库运行，不等于真实第三方作者或桌面客户端已验收。
