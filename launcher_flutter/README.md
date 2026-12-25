# 鲸鲸 Flutter 启动器

Windows 安装包入口已切换到 Flutter；WPF 源码停止功能维护，仅保留为历史参考。旧的 Rust/GTK
Linux 启动器已移除，Flutter 的 Linux 平台工程继续保留。Windows 运行包保留
`WhaleLauncher.exe` 名称，DLL 放在 EXE 同级，
Flutter 资源放在 `launcher_runtime/`，用户数据仍只在 `data/`。语音设置与发送使用
包内 Python/WinRT，不再需要 .NET 桌面运行时。

## 已搭好的框架

- `1240x800` 初始窗口，最小 `880x508`
- 顶栏 `58`、底栏 `30`、完整侧栏 `186`、紧凑侧栏 `68`
- 10 个页面入口与响应式侧栏
- WPF 对应的颜色、字号、圆角、间距 token
- 共享按钮、卡片、字段、Chip、CheckBox、ComboBox、Expander、弹窗
- 设置页、插件市场页、诊断页的基础结构
- 现有 `data/launcher-ui.json` 和 `/api/*` 配置读取
- Windows / Linux 内核与桥接进程入口，macOS 明确显示桥接不可用
- 设置字段由 Flutter 的 `assets/config/windows-settings.json` 定义。改动字段时同步核对内核的默认值、读取路径和保存接口，并运行 `node tests/flutter-settings-contract.test.js`（仓库根目录）和 Flutter 设置回归。
- [表情资源包](../docs/表情包制作与分享.md)支持单图标注、按含义选图、整类或多选制包、本地 ZIP 导入及市场安装。进入表情包市场时读取独立的 `index-stickers.json`。
- 插件市场读取真实 `index-v5.json`，支持镜像下载、大小和 SHA-256 校验
- 普通插件 ZIP 只允许 `plugin.json` 与该等级入口；1 级可执行主题可带已声明的 `ui/` 与 `background/` 资源
- 插件安装、设置、启用、停用和卸载会在本地保留可回滚快照
- 独立 `kind: "theme"` 主题：全局颜色/字体/尺寸 token、HTML/动态壁纸、声明式 Widget/Dart/HTML 页面 surface；清单不带数字等级
- 主题支持覆盖全部 10 个页面（`pages: ["*"]`），包括包内静态/GIF/HTML 壁纸、声明式 Flutter Widget、Dart Flutter Widget、HTML 与本地脚本
- 主题可覆盖字体、字号缩放、圆角、间距、弹窗底色/描边；`Ok/Warn/Bad` 状态色不可覆盖
- 系统拒绝写入原 `data/plugins` 时，会自动回退到用户可写目录，原配置目录仍优先读取

## 验证

在本目录运行静态检查和测试：

```powershell
flutter analyze
flutter test
node scripts/test-local-configuration.cjs
```

从仓库根目录构建 Windows 启动器，版本读取本地 `package.json`：

```powershell
$launcherVersion = (Get-Content package.json -Raw | ConvertFrom-Json).version
pwsh -NoProfile -File launcher_flutter/scripts/build-windows.ps1 -Version $launcherVersion
# Flutter 不在 PATH 时，另传 -Flutter 'C:\path\to\flutter.bat'
```

需要 Flutter SDK、Visual Studio C++ 桌面构建工具、Windows SDK 和 PATH 中的 `nuget.exe`。脚本临时设置 `pubspec.yaml` 的构建版本，结束后恢复原文件，并检查产物版本和运行资源。

产物目录为 `build/windows/x64/runner/Release/`。运行或分发时保留完整目录，包括 EXE、同级 DLL 与 `launcher_runtime/`，不要只把 EXE 复制到别处。安装包由仓库的 GitHub Actions 构建，步骤见 [打包与签名](../docs/打包与签名.md)。

可执行主题需要动态 Flutter Widget，Windows 发布构建使用
`--no-tree-shake-icons`；WebView 插件还要求 PATH 中能找到 `nuget.exe`。

在线市场冒烟测试：

```powershell
$env:WHALE_LIVE_MARKET = '1'
flutter test test\plugin_market_live_test.dart
```

WPF 参考截图保存在 `.preview/wpf/`，后续用于 golden 和人工对照。

主题包兼容与可执行主题格式见 [docs/theme-packages.md](docs/theme-packages.md)。
本轮 WPF 差距与测试证据见 [docs/parity-repairs.md](docs/parity-repairs.md)。


## 当前实现与验证边界（2026-12-13）

本地源码版本为 `4.5.2`。目前入口已接入内核与桥接启停、在线和离线配置、人设、表情包、语音、朋友圈、提醒与主动搭话、插件市场、诊断和更新检查。状态页的官网、教程、公告与手机控制操作也已接线；具体平台能力以 `lib/platform/` 的实现为准。

- 离线配置复用宿主 `launcherSnapshot.js`，串行保存，保留宿主校验与配置优先级；内核不可用时限制探测等待并短暂复用状态缓存。
- 插件设置保存失败时保留输入，成功后关闭；弹窗支持正文滚动与窄屏按钮换行。
- 更新检查优先读取正式 Release 的清单，并短暂复用成功结果；启动器显示的应用版本读取安装目录 `package.json`。
- 退出时取消轮询并清理自有进程；检测到外部内核时只连接，不在普通停止时将其终止。

实现存在不等于本轮完成验收。自动回归、Windows 构建、安装烟测、真实微信联调和 Linux/macOS 实机验证需分别记录结果；假 API 和隔离数据目录的测试不能当作真实微信发送验证。历史专项检查见本目录 `docs/`，不能直接当作当前全量验收报告。
