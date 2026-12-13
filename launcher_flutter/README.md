# 鲸鲸 Flutter 启动器

Windows 安装包入口已切换到 Flutter；WPF 源码保留为回退参考。旧的 Rust/GTK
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
- 设置字段直接读取 WPF 导出的 `windows-settings.json`，覆盖 11 个分组、76 个字段
- 插件市场读取真实 `index-v5.json`，支持镜像下载、大小和 SHA-256 校验
- 普通插件 ZIP 只允许 `plugin.json` 与该等级入口；1 级可执行主题可带已声明的 `ui/` 与 `background/` 资源
- 插件安装、设置、启用、停用和卸载会在本地保留可回滚快照
- 独立 `kind: "theme"` 主题：全局颜色/字体/尺寸 token、HTML/动态壁纸、声明式 Widget/Dart/HTML 页面 surface；清单不带数字等级
- 主题支持覆盖全部 10 个页面（`pages: ["*"]`），包括包内静态/GIF/HTML 壁纸、声明式 Flutter Widget、Dart Flutter Widget、HTML 与本地脚本
- 主题可覆盖字体、字号缩放、圆角、间距、弹窗底色/描边；`Ok/Warn/Bad` 状态色不可覆盖
- 系统拒绝写入原 `data/plugins` 时，会自动回退到用户可写目录，原配置目录仍优先读取

## 验证

```powershell
& 'D:\yg\knowcamp\tools\FVM\default\bin\flutter.bat' analyze
& 'D:\yg\knowcamp\tools\FVM\default\bin\flutter.bat' test
& 'D:\yg\knowcamp\tools\FVM\default\bin\flutter.bat' build bundle
$env:PATH = 'C:\BuildTools;' + $env:PATH
pwsh -NoProfile -File scripts\build-windows.ps1 `
  -Version 4.4.0 `
  -Flutter 'D:\yg\knowcamp\tools\FVM\default\bin\flutter.bat'
```

当前机器使用最小化 Visual Studio Build Tools：

```text
C:\BuildTools\VS2022
MSVC 14.44
Windows SDK 10.0.22621.0
NuGet 8.0.1（C:\BuildTools\nuget.exe）
```

可执行主题需要动态 Flutter Widget，Windows 发布构建使用
`--no-tree-shake-icons`；WebView 插件还要求 PATH 中能找到 `nuget.exe`。

在线市场冒烟测试：

```powershell
$env:WHALE_LIVE_MARKET = '1'
& 'D:\yg\knowcamp\tools\FVM\default\bin\flutter.bat' test test\plugin_market_live_test.dart
```

WPF 参考截图保存在 `.preview/wpf/`，后续用于 golden 和人工对照。

主题包兼容与可执行主题格式见 [docs/theme-packages.md](docs/theme-packages.md)。
本轮 WPF 差距与测试证据见 [docs/parity-repairs.md](docs/parity-repairs.md)。


## 本地回归验证（2026-12-10）

修复分支 `fix/flutter-launcher-regressions`，不推送。WPF 源码保留，Windows 安装包改用 Flutter。

- 后台轮询与启动/停止操作状态分离；进程退出后不再继续显示为自有运行进程。
- 离线配置复用宿主 `launcherSnapshot.js`，串行保存，保留宿主校验与配置优先级。
- 人设使用 `/api/persona`；表情包使用 `sticker.*`；提醒使用 `reminder.*`。
- 通用表单支持停止输入三秒/失焦保存，复选框与下拉立即保存。
- 桥接账号刷新、切换、重启分别走对应真实动作；兼容项恢复读取和保存。
- 插件市场增加页面内强制免责声明、五份本地文档菜单和独立纯数据人设目录。
- 诊断日志高度与桌面滚动控制器已修复；窄屏工具栏换行。

验证命令：

```powershell
flutter analyze --no-pub
flutter test --no-pub
node scripts/test-local-configuration.cjs
flutter test integration_test/launcher_smoke_test.dart -d windows --no-pub
flutter build windows --release --no-pub
```

验收仍待完成：状态页主机/远程控制原生能力与用量明细、人设预设管理全部动作、
表情分类管理全部动作、语音与朋友圈旧有占位接口、设置页所有服务商切换联动、
插件本地人设包导入及全部授权流程、真实微信联调、WPF 并排截图和 Linux/macOS 实机。
这些项目不能计入已完成；当前回归用假 API 和隔离数据目录，不发送真实微信消息。
