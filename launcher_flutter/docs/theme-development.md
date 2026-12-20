# 开发和打包 HTML 主题

当前工具适用于 Schema 2 完整 HTML 主题。先复制 [完整示例](../examples/html-full-theme)，修改 plugin.json 与 theme.json 的 id、名称和版本，保持两个 id 一致。布局入口是 ui/index.html，样式和图片通过相对路径加载，ui.script 由宿主加载后执行，HTML 不要再重复引用该脚本。

在仓库根目录运行以下命令，只需要 Node 22 或更新版本，无需安装 npm 依赖。

```sh
node scripts/theme-dev.js validate launcher_flutter/examples/html-full-theme
node scripts/theme-dev.js pack launcher_flutter/examples/html-full-theme artifacts/my-theme.zip
node scripts/theme-dev.js serve launcher_flutter/examples/html-full-theme 4173
```

输出目录需要预先存在。为避免覆盖已有主题包，打包工具拒绝覆盖已有文件。工具只打包声明的文件，README、浏览器预览文件和其他源码不会进入 ZIP。它检查资源路径、链接、文件存在性、重复声明、类型、UTF-8 和体积限制。宿主的导入校验仍是安装兼容性的最终判断，当前工具不代替完整 Flutter 协议校验。

## 浏览器预览

开发时可创建独立 preview.html，复制入口 HTML 的结构，在 body 末尾按顺序加载 [mock-sdk.js](../examples/theme-dev/mock-sdk.js) 和主题 app.js。这个模拟 SDK 提供当前只读接口与原生导航请求事件。不要将预览脚本加入发布清单。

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

## 安装及发布

在鲸鲸插件管理页选择本地导入 ZIP，检查主题信息后应用。初次应用前确认来源可信。用原生恢复入口验证发生错误后仍可管理主题。只有 HTML、CSS 和 JavaScript 的变更无需编译 Flutter。

发布到 WG-plugins 前，保留 ZIP、版本号和测试记录，按该仓库当前贡献说明提交主题及市场元数据。当前文档没有承诺市场自动收录或在线更新兼容，正式发布流程仍需在市场协议完成后验收。
