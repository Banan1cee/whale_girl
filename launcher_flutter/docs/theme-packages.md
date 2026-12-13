# 主题包兼容与执行规范

WPF 启动器保留不动。本文只描述 Flutter 启动器对 `whale-plugin/1` 主题包的兼容规则。

## 0 级：纯数据主题

0 级格式不变：

- ZIP 根目录只有 `plugin.json` 和 `theme.json`。
- `runtime` 必须是 `theme-data`，`entry` 必须是 `theme.json`。
- `theme.json` 继续支持 `colors`、`font`、`metrics`、`dialog`。
- 主题 ID 必须与插件清单 ID 一致。
- 不支持背景文件、HTML、脚本或运行时界面。

现有 0 级主题无需改包。Flutter 使用相同的字段白名单、对比度门槛和安全色保护；
`Ok`、`Warn`、`Bad` 不会被主题覆盖。

## 1 级：可执行主题

1 级 `wasm-restricted` 继续保留给受限 Wasm 工具。可执行主题使用独立的
`runtime: "theme-runtime"` 与 `entry: "theme.json"`，避免旧 1 级工具被误当成主题。

可执行主题 ZIP 包含：

```text
plugin.json
theme.json
background/<background image>   # 可选
ui/<界面资源>                    # 至少一个
```

`theme.json` 在原主题字段之外可增加：

```json
{
  "background": {
    "image": "background/backdrop.png",
    "fit": "cover",
    "blur": 8,
    "opacity": 0.9
  },
  "ui": {
    "surfaces": [
      {
        "pages": ["status", "settings"],
        "engine": "widget",
        "entry": "ui/dashboard.json",
        "mode": "replace"
      },
      {
        "page": "diagnostics",
        "engine": "dart",
        "entry": "ui/diagnostics.dart",
        "class": "DiagnosticsTheme",
        "mode": "replace"
      },
      {
        "page": "persona",
        "engine": "html",
        "entry": "ui/persona.html",
        "script": "ui/persona.js",
        "mode": "overlay"
      }
    ]
  }
}
```

页面名固定为：

`status`、`persona`、`stickers`、`voice`、`moments`、`reminders`、
`bridge`、`diagnostics`、`plugins`、`settings`。

`mode` 只有 `replace` 和 `overlay`：

- `replace` 替换页面内容，主窗口顶栏、侧栏和底栏仍由启动器控制。
- `overlay` 在页面内容上叠加主题界面，导航和宿主安全检查仍保留。

## 三种界面运行时

- `widget`：包内 JSON 声明安全 Flutter Widget 树。支持文本、行/列、容器、
  图片、按钮、间距和页面跳转。
- `dart`：包内 Dart 源码通过 `flutter_eval` 编译为 Flutter Widget。入口类需提供
  一个接收 `String page` 的构造函数。
- `html`：包内 HTML 在本机 WebView 中显示；可选 `script` 会在页面加载完成后执行。

三种运行时默认没有宿主文件、网络和方法通道权限。HTML 仅允许 `file/data/about`
资源，外部网络请求会被拒绝。主题代码不能绕过启动器确认弹窗、危险操作确认或安全色规则。

## 资源限制

- 单个界面文件不超过 2 MiB。
- Widget JSON 不超过 512 KiB。
- 背景图不超过 5 MiB，只接受 PNG/JPEG/WebP。
- ZIP 总量继续受 16 MiB 总限制。
- 资源路径必须是包内相对路径，拒绝绝对路径、`..`、符号链接和未声明文件。

## 生命周期

1. 安装时校验清单、主题 ID、资源声明、文件大小和 ZIP 内容。
2. 启动器显式确认后才应用可执行主题。
3. 主题数据写入 `data/launcher-theme.json`，资源仍从插件安装目录读取。
4. 重启时重新校验插件存在、资源哈希和主题归属；失败则回退内置外观。
5. 停用或卸载后清除当前主题，安装目录中的资源按清单清理。

## 验证入口

- `test/launcher_theme_package_test.dart`
- `test/launcher_theme_surface_test.dart`
- `test/theme_token_coverage_test.dart`
- `test/plugin_market_service_test.dart`
- `test/plugin_market_archives_test.dart`
- `tests/plugin-settings-schema.test.js`
