# 鲸鲸 Flutter 启动器

Windows 源码版本见 [package.json](../package.json)，启动器版本见 [pubspec.yaml](pubspec.yaml)。已发布功能请查阅 [Releases](https://github.com/Banan1cee/whale_girl/releases)。
Windows 安装包入口已切换到 Flutter；仓库根的旧 WPF 源码停止功能维护，仅保留作历史参考。
Linux 平台工程继续保留，macOS 只保留应用壳（当前没有 macOS 微信桥接，界面会明确显示不可用）。

Windows 运行包保留 `WhaleLauncher.exe` 名称，DLL 放在 EXE 同级，Flutter 资源放在
`launcher_runtime/`，用户数据仍只在 `data/`。语音设置与发送使用包内 Python/WinRT，
不需要 .NET 桌面运行时。

## 当前功能

- 11 个页面入口（状态、人设、表情包、语音发送、朋友圈、主动与提醒、微信桥接、诊断、
  插件市场、外观与主题、设置），支持完整侧栏与紧凑侧栏；窗口初始大小按屏幕可见区域自适应，
  最小 `880x508`。顶栏、底栏和侧栏尺寸使用 `lib/ui/tokens/launcher_tokens.dart` 的 token。
- 内核与桥接控制：Windows 由启动器管理内核与 Python 桥接；Linux 通过 Runtime Supervisor
  的 Unix 控制套接字启动/停止；macOS 不提供微信桥接。普通停止只清理启动器自有进程，
  检测到外部内核时只连接。
- 在线配置与离线配置：离线配置复用宿主 `launcherSnapshot.js`，串行保存并保留宿主校验与
  配置优先级；内核不可用时限制探测等待并短暂复用状态缓存。设置字段由
  `assets/config/windows-settings.json` 定义，改动时需同步核对内核默认值、读取路径和保存接口。
- 人设、记忆与知识库：知识库管理在**人设页的「上下文与记忆」分区**（`KnowledgePanel`），
  支持按聊天教学、全局/个人/群聊作用域和 UTF-8 TXT/Markdown 导入；后端 `/api/knowledge*`
  仍只允许本机回环。设置页不再渲染知识库面板。自动记忆只读取当前聊天中当前说话人的内容，
  不存在跨会话共享池。
- 表情包：单图标注、按含义选图、整类或多选制包、本地 ZIP 导入和表情包市场（独立
  `index-stickers.json`）。「最近发图」可查看投递结果，符合条件时可手动补发原图。说明见 [表情包制作与分享](../docs/表情包制作与分享.md)。
- 插件与主题：插件市场读取真实 `index-v5.json`，支持镜像下载、大小与 SHA-256 校验、本地 ZIP
  安装、设置、启停、卸载和可回滚快照。“从本地安装…”在插件市场页；已安装主题在「外观与主题」
  页切换与恢复。主题是独立的 `kind: "theme"` 包，支持全局颜色/字体/尺寸 token、HTML/动态壁纸、
  声明式 Flutter Widget、Dart Flutter Widget、HTML 页面、包内脚本与主题 SDK 权限。
  Windows 版在「外观与主题」提供原生外观与内置的[鲸鲸 · 玻璃构成](examples/whalehaus)。
  内置资源直接随 Flutter 发布，与市场下载的同名包分别保存偏好。插件市场管理主题文件。
  4.10.0 支持导入单个 HTML 壁纸、JSON 样式和多文件 ZIP。通用 HTML 主题仍可声明其他平台。
  安装、启停和卸载插件后，市场和主题页会同步更新。插件换包后需重新授权。
  完整主题可以保留当前界面试载新版，失败时仍可操作原页面。
- 状态、提醒、朋友圈、诊断与更新检查均已接线；更新检查优先读取正式 Release 清单并短暂复用
  成功结果，应用版本读取安装目录 `package.json`。具体平台能力以 `lib/platform/` 的实现为准。
- 系统拒绝写入原 `data/plugins` 时自动回退到用户可写目录，原配置目录仍优先读取。

## 主题开发文档

- [统一主题包协议](docs/theme-packages.md)：清单、资源限制、HTML 布局、顶栏与预览图。
- [开发和打包 HTML 主题](docs/theme-development.md)：校验、打包、浏览器预览与主题工程模板。
- [HTML 主题 SDK](docs/theme-sdk.md) 与 [SDK 操作说明](docs/theme-sdk-operations.md)：接口、事件、
  权限、原生确认、错误与验证边界；编辑器类型声明见 [`docs/whale.d.ts`](docs/whale.d.ts)。
- [业务页面与主题接口映射](docs/theme-business-interfaces.md)：各原生页面已实现的主题能力与限制。
- 内置 [鲸鲸 · 玻璃构成](examples/whalehaus) 的资源结构、校验方法和打包命令见[开发文档](docs/theme-development.md)。

## 验证

在 `launcher_flutter/` 目录运行静态检查和测试：

```powershell
flutter analyze
flutter test
node scripts/test-local-configuration.cjs
```

在有桌面会话和 WebView2 的 Windows 上另跑一次主题点击验收，保持窗口可见。

```powershell
flutter test -d windows integration_test/theme_mouse_test.dart
```

用例沿 Flutter 鼠标命中路径操作 WebView2。网页只提供控件位置和可见内容。切页要等正文出现，并核对图库多选、搜索、收展、弹窗、主题往返及持久化结果。在隔离的空安装目录里单击「启动鲸鲸」，确认页面会解释缺失文件并提供重试。此项不连接微信。

交付时还要打开实际 Windows 包，从看到的控件位置操作，记录点击前后的界面。分别注明桌面实点、集成检查与协议检查的结果。直接调用业务回调、向网页注入点击或放一个临时按钮，都无法说明用户能点到原来的按钮。

在仓库根目录还需要运行：

```powershell
node tests/flutter-settings-contract.test.js
node tests/theme-webview-frames.test.js
node scripts/check-layers.js
```

在本目录运行 `node scripts/test-local-configuration.cjs` 不需要 Flutter，验证离线配置的读取与
串行保存。

## Windows 构建

Windows 启动器在第一次打开网页时创建图形设备。Flutter 3.50.2 会提示独立界面线程选项将来可能移除。
当前构建用它隔离 WebView2 初始化期间的平台线程等待。若 SDK 缺少该选项，启动器沿用引擎默认调度。
升级引擎或网页插件时，请复测首次应用主题、隐藏与恢复页面、加载途中关窗和就绪后立即关窗。
Windows 专用处理都在 `windows/`，通用 HTML 主题按平台选择资源通道。

从仓库根目录构建 Windows 启动器，版本读取本地 `package.json`：

```powershell
$launcherVersion = (Get-Content package.json -Raw | ConvertFrom-Json).version
pwsh -NoProfile -File launcher_flutter/scripts/build-windows.ps1 -Version $launcherVersion
# Flutter 不在 PATH 时，另传 -Flutter 'C:\path\to\flutter.bat'
```

需要 Flutter SDK、Visual Studio C++ 桌面构建工具、Windows SDK 和 PATH 中的 `nuget.exe`。
脚本临时设置 `pubspec.yaml` 的构建版本，结束后恢复原文件，并检查产物版本与运行资源。
发布构建使用 `flutter build windows --release --no-tree-shake-icons`（动态 Flutter Widget 主题
需要 `--no-tree-shake-icons`；WebView 依赖需要 `nuget.exe`）。

产物目录为 `build/windows/x64/runner/Release/`。运行或分发时保留完整目录，包括 EXE、同级 DLL
与 `launcher_runtime/`，不要只把 EXE 复制到别处。安装包、签名与烟测由
[GitHub Actions 工作流](../docs/打包与签名.md)构建，不在本机构建。

## Linux 构建

Ubuntu 24.04 的构建依赖、可选网页主题组件和窗口启动测试见
[Linux 部署与验收](../docs/linux-deployment.md#从源码构建桌面启动器)。
在源码目录运行时保留上级项目目录，启动器需要其中的 `linux/bin/whale-linux` 和本地配置脚本。

## 验证边界

Flutter 单元/组件测试、JavaScript SDK 契约测试和 Windows release 构建只证明对应的自动化路径。
它们不能替代桌面端真实启动、人工点击冒烟、安装包安装、真实微信 UIA/收发联调，也不能证明
Linux/macOS 原生 WebView、输入法、音频与安装环境已经验收；假 API 与隔离数据目录的测试不等同
真实微信发送验证。Linux 的账号、真实收发与长期稳定性认证要求见
[Linux 部署与验收](../docs/linux-deployment.md)。

历史 WPF 参考截图保存在 `.preview/wpf/`，仅用于历史视觉对照。
