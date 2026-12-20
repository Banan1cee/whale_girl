# 极简白 HTML 主题

此示例使用顶部导航、白色背景和紧凑状态表格，与潮汐工作台采用不同布局。提供真实宿主运行快照、状态事件、版本信息与十个原生业务页面的入口。业务写操作通过 Flutter 原生页面完成。

清单脚本完成首屏初始化后调用 `whale.theme.ready()`，供宿主确认候选界面可显示。HTML 不直接引用该脚本。

从仓库根目录启动浏览器模拟预览，或校验打包。

```sh
node scripts/theme-dev.js serve launcher_flutter/examples/html-light-theme 4174
node scripts/theme-dev.js validate launcher_flutter/examples/html-light-theme
node scripts/theme-dev.js pack launcher_flutter/examples/html-light-theme artifacts/html-light-theme.zip
```

打包工具仅打包清单声明的五个文件，不包含 README。浏览器预览中的数据是模拟值，实际平台兼容、安装、微信连接及持续切换仍需客户端验收。
