# HTML 完整主题示例

此目录是 schema 2 完整主题的可读源文件。它使用相对链接加载 CSS、JS 和 SVG，通过 `window.whale` 读取版本与运行状态，并请求打开原生设置页。

目录不是可直接安装的 ZIP。打包时，ZIP 根目录必须按原样包含 `plugin.json`、`theme.json` 和 `ui/` 目录。不要加入此 README 或额外未声明的文件，否则当前包校验器会拒绝它。

主题 SDK 与 schema 的准确接口及限制见 [`../../docs/theme-sdk.md`](../../docs/theme-sdk.md) 和 [`../../docs/theme-packages.md`](../../docs/theme-packages.md)。
