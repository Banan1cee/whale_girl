# 用功能区制作鲸鲸完整主题

适用于 Windows 4.10.0 配套启动器、完整 HTML 主题和 SDK 1.1.0。包格式继续使用 schema 1。

作者可以用 `selfdraw` 模板自行渲染分区，也可以在 `workspace` 模板中嵌入宿主表单。两者都可自定顶栏、导航、分组、快捷键和动效。当前 SDK 支持 54 个业务分区和 290 个操作入口，运行时请读取可用状态。宿主负责业务校验、敏感输入和授权。完整主题与独立启动动画在「外观与主题」切换，插件市场负责文件管理。

新建自绘工程可运行 `node scripts/theme-dev.js init my-desk selfdraw`。先读工程中的 `README.md`，再运行 `node scripts/theme-dev.js locate my-desk persona.presets` 查看修改入口、分区命令、读取权限与执行路径。精简模板从 `ui/app.js` 开始，玻璃构成从 `ui/pages/persona.js` 开始。结构由作者决定。完整说明和类型见 `.whale-dev/theme-self-draw.md` 和 `.whale-dev/whale.d.ts`。下文演示嵌入式编辑器。

## 从模板开始

解压作者工具，在有 Node.js 22 或更高版本的电脑上打开工具根目录。无需安装 npm 依赖。

~~~powershell
node scripts/theme-dev.js init ../my-skin workspace
cd ../my-skin
node .whale-dev/theme-dev.js serve . 4173
~~~

Windows 4.10 配套版中，选择主题后直接使用清单声明的能力。无需逐项授权。调用写入、窗口操作或页面命令时，从用户的点击或键盘操作直接发起。一次输入对应一次请求，批量保存使用字段补丁。预加载、后台页面、过期页面和定时任务不能代替用户操作，遇到 `USER_ACTION_REQUIRED` 等待用户再次操作，不自动重试。已选中的有效条目会直接调用原版按钮，缺少目标时宿主提供选择器。删除、取消提醒、重启内核、覆盖未保存的人设及安装功能插件仍保留原版的业务确认。新建定时提醒会核对收件人、内容和发送时间。

浏览器打开 http://127.0.0.1:4173 。修改 `ui/index.html`、`ui/style.css` 和 `ui/app.js` 后刷新。预览复用宿主的测量、弹窗和绑定逻辑，用模拟数据标注功能区位置。实际 Windows 控件和业务结果要在配套启动器验收。单独打开另一个终端，在主题目录执行打包。

~~~powershell
node .whale-dev/theme-dev.js validate .
node .whale-dev/theme-dev.js pack . ../my-skin.zip
~~~

从启动器的「插件管理」安装 ZIP，在「外观与主题 → 我的主题」应用。调试同一 ID 时同时递增两个清单的 version。独立工程带上 `.whale-dev` 即可迁移开发，打包工具只收入声明的文件。

## 最少需要哪些代码

保留模板的清单和资源引用。完整主题将 `type` 与 `ui.layout` 设为 `full`，`ui.engine` 为 `html`，`ui.fallback` 为 `native`。清单里用以下片段声明宿主能力。

~~~json
{
  "compatibility": { "sdk": "^1.1.0", "platforms": ["windows"] },
  "permissions": ["runtime.read", "navigation", "features.embed", "features.invoke"]
}
~~~

把导航放到任意位置。下例从图库开始，保留搜索、直接编辑模型、安装插件、全部操作和系统工具栏。SDK 由启动器注入，`ui.script` 由宿主单独加载一次。

~~~html
<header>
  <button data-whale-field="model">编辑模型</button>
  <button data-whale-run="plugins.overview#install">安装本地包</button>
  <button data-whale-menu>全部操作</button>
  <div data-whale-toolbar></div>
</header>
<aside>
  <input data-whale-search type="search" aria-label="搜索功能和字段">
  <nav data-whale-directory></nav>
</aside>
<main data-whale-slot="stickers.gallery"></main>
<output role="status"></output>
~~~

~~~css
body {margin:0; height:100vh; display:grid; grid-template:60px minmax(0,1fr) / 200px minmax(0,1fr)}
header {grid-column:1/-1; display:flex; align-items:center; gap:12px}
aside {overflow:auto}
nav {display:grid}
[data-whale-toolbar] {width:288px; height:48px; margin-left:auto}
[data-whale-slot] {min-width:0; min-height:0}
~~~

~~~js
(async () => {
  await whale.ready()
  document.addEventListener('whale:featureerror', e => {
    document.querySelector('output').textContent = e.detail.code
  })
  await whale.theme.ready()
  const ui = await whale.features.bind(document, {accent:'#184FDF', flat:true})
  // 在组件销毁前可以 await ui.dispose()
})()
~~~

准备好静态布局和错误提示后再确认就绪。候选主题在确认前无法使用功能区。可用 `whale.capabilities.get()` 查询 `featuresEmbed`、`featuresToolbar`、`featuresInvoke`、`settingsFields`、`settingsFieldsRead`、`settingsFieldsWrite`。

## 只写 HTML 也能做的操作

| 属性 | 用法 |
|---|---|
| `data-whale-slot` | 放当前编辑区。可给首个功能 ID，留空则由按钮或 `ui.show(id)` 选择 |
| `data-whale-toolbar` | 放系统状态和宿主操作。单独留出空间，保持足够宽度 |
| `data-whale-directory` | 由宿主目录生成按钮，选中态为 `[aria-pressed=true]`。容器内容会替换 |
| `data-whale-search` | 配合目录，匹配名称、关键字、ID 和字段路径。Ctrl+K 聚焦，Enter 打开首项 |
| `data-whale-show="voice.model"` | 在现有槽位切换到语音模型 |
| `data-whale-open="moments.interact"` | 在主题内弹出朋友圈操作，关闭后还原编辑区 |
| `data-whale-field="model"` | 由设置目录定位到模型名控件。条件字段会提示前置条件 |
| `data-whale-invoke="save"` | 请求当前功能区的保存动作 |
| `data-whale-run="plugins.overview#install"` | 打开指定功能区并发起安装，保留免责声明与文件选择 |
| `data-whale-menu` | 自动显示当前操作和禁用状态，取消不会执行。可用 `[data-whale-commands]`、`[data-whale-command]` 调整外观 |

`bind` 使用事件委托，动态插入的按钮也可用。绑定触发 `whale:presented` 时，`event.detail.id` 是已展示的功能区。绑定失败通过 `whale:featureerror` 传递 `event.detail.code`。程序调用使用 Promise，调用方捕获异常。自绘导航可监听宿主的 `navigation.changed` 和窗口的 `whale:features.search`，示例工程已处理导航同步。

## 自绘界面与调用

已有路由的主题可直接用方法。下例单独使用，避免对同一槽位再次绑定。

~~~js
const features = await whale.features.list()
const panel = await whale.features.mount('#editor', 'settings.api.chat', {
  accent:'#184FDF', dark:false, still:false, flat:true, headerActions:['test']
})
const actions = await panel.actions()
const test = actions.find(item => item.action === 'test')
const button = document.querySelector('#test')
button.disabled = !test?.enabled
button.onclick = async () => {
  try { await panel.invoke('test') }
  catch (error) { document.querySelector('output').textContent = error.code }
}
~~~

- `features.list()` 返回 `id`、`page`、`label`、`keywords`、`actions`。按需要重排或只显示部分入口。每次打开菜单时用 `panel.actions()` 取最新的 `action`、`label` 和 `enabled`，不要缓存可用状态。
- `panel.menu()` 或 `whale.features.menu()` 显示内置命令菜单，取消返回 null。自绘按钮可调用 `panel.invoke(action)` 或 `whale.features.invoke(id, action)`，只对正在展示的功能区生效。宿主核对状态并调用对应按钮。完成回调不表示外部服务已执行成功，应从业务界面读取结果。
- `panel.update({dark:true})` 更新样式，`panel.dispose()` 或 `whale.features.unmount()` 卸载编辑区。独立工具栏由 `await whale.features.toolbar('#system', options)` 创建，使用它自己的 update 和 dispose。
- `ui.show(id, options)` 返回面板句柄。`ui.panel`、`ui.toolbar` 指向绑定的组件。离开主题前可调用 `await ui.dispose()`。
- `await whale.features.open('persona.knowledge')` 弹出编辑器。`await whale.features.run('plugins.overview','install')` 还会发起一个动作。返回句柄的 `await editor.close()` 或 `await editor.dispose()` 主动关闭，`await editor.closed` 等待窗口关闭。用户取消选择时 run 会恢复先前的编辑器并拒绝 Promise。

### 位置、样式与草稿

一个完整主题文档同时有一个业务编辑区和一个系统工具栏。编辑区至少预留 360 × 128 逻辑像素。控件是由 Flutter 绘制的独立层，HTML 不能给其中的某个输入框套 CSS。可选样式包括六位十六进制 `accent`，布尔值 `dark`、`still`、`visible` 和 `flat`，以及需要定位的 `field`。用 `flat:true` 将标题和背景交给主题。将已自行提供按钮的操作 ID 放入 `headerActions`，宿主会收起匹配的重复标题按钮。

可在 `theme.json.dialog` 统一设置确认框、输入框、菜单、功能选择器和业务弹窗。运行 `node .whale-dev/theme-dev.js dialogs routes` 查看内置名称。想要自定义 HTML 编辑器，可以给标题加 `data-whale-title`，给操作按钮加 `data-whale-role="confirm"`，再调用 `whale.dialogs.decorate(element, 'editor')`。调用宿主弹窗和单独设计按钮的示例见工程里的 `.whale-dev/theme-self-draw.md`。

SDK 监听尺寸、滚动、隐藏状态和对话框。在界面上使用标准 `<dialog>.showModal()`，控件会自动避让。自绘遮罩应先 `await panel.update({visible:false})`，关闭时恢复 true。避免把槽位放到有复杂裁切、三维变换或持续位移动画的容器内。

切换前宿主会尝试提交需要自动保存的内容。收到 `SAVE_PENDING` 时保留原界面与句柄，用户校正后再试。可先 await 新挂载再移除旧容器。忙碌时可能返回 `FEATURE_BUSY`，切换后旧调用可能返回 `FEATURE_INACTIVE` 或 `THEME_INACTIVE`。操作暂不可用时为 `FEATURE_UNAVAILABLE`。取消选择返回 `USER_CANCELLED`，缺少声明或拒绝设置写入为 `PERMISSION_DENIED`。不要自动重复有副作用的操作。

## 字段与权限

| 申请项 | 允许的调用 |
|---|---|
| `features.embed` | 列出功能区、挂载编辑区和工具栏、读取操作状态、列出并定位设置字段 |
| `features.invoke` | 需要同时声明 features.embed，允许请求当前功能区命令。编辑器内点击原有控件沿用原确认流程 |
| `settings.fields.read` | 按路径读取标有 direct 的布尔或数值字段 |
| `settings.fields.write` | 由用户提交，校验字段、上下限和整数规则后写入 |
| 既有业务权限 | 沿用运行控制、人设、语音、提醒等各自的 SDK 权限。嵌入编辑器不会自动获得这些数据 |

~~~js
const fields = await whale.settings.fields()
const model = fields.find(f => f.path === 'model')
if (model) await whale.settings.openField(model.path)
~~~

字段描述包括 path、feature、kind、label、unit、direct 和适用的选项与范围。当前 78 个路径都能定位，32 个允许直接读写。启用条件不满足时显示相应说明。密钥、目录、人员和资源选择由宿主编辑器完成，不会向主题脚本交付敏感原值。两项字段授权都要搭配 `features.embed` 使用。

~~~js
// 以下调用另需 settings.fields.read 和 settings.fields.write。
const path = 'deepseek.temperature'
const current = await whale.settings.readFields([path])
// 在用户提交表单后执行
await whale.settings.updateFields({[path]:0.8})
~~~

`readFields` 一次接收 1 至 64 个路径。`updateFields` 只接受扁平路径键和值，未知路径、非直接字段、错误类型或越界会拒绝整次变更。不得在失败后清空用户尚未提交的表单。

## 直接操作列表中的项目

可以单独放置一个“编辑图片”或“插件设置”按钮。使用 `features.run` 时，启动器展示相应功能区，并在窗口内显示可搜索的选择框。导入本地包会进入文件选择和预览。模板中也能用 HTML 属性，例如 `<button data-whale-run="stickers.packs#importLocal">导入表情包</button>`。

~~~js
await whale.features.run('stickers.gallery', 'editImage')
await whale.features.run('plugins.plugins', 'settings')
await whale.features.run('moments.assistant', 'reviewReply')
~~~

每行是一个单独的按钮示例。需要 `features.embed` 和 `features.invoke`。也可以在已挂载的面板调用 `panel.invoke('editImage')`。选择框由用户操作，主题只得到完成或取消状态。预览环境使用示例数据。账号、插件版本或目标改变后，宿主会再核对列表。对象消失、重复或不可用时，调用返回 `FEATURE_UNAVAILABLE`。用户关闭选择框时返回 `USER_CANCELLED`。

## 功能区和操作 ID

下表由配套启动器目录生成。每行对应一个功能区，共 11 个页面、54 个功能区和 290 个“功能区 + 操作”组合。不同功能区可使用相同操作名。生成的项目自带 `.whale-dev/catalog.json` 和 `.whale-dev/whale.d.ts`。用 `node .whale-dev/theme-dev.js list 图库` 搜索命令或字段。

| 功能区 | ID | 操作 |
|---|---|---|
| 运行概览 | `status.overview` | `refresh` |
| 最近活动 | `status.activity` | `refresh` |
| 用量统计 | `status.usage` | `refresh` |
| 主机与远程 | `status.host` | `refresh`、`refreshHost`、`displayOff`、`guide` |
| 预设管理 | `persona.presets` | `refresh`、`save`、`export`、`create`、`rename`、`update`、`resetMarket`、`delete`、`exportPrompt`、`discard`、`editTitle`、`apply` |
| 性格与身份 | `persona.profile` | `refresh`、`save`、`discard` |
| 主人账号 | `persona.owners` | `refresh`、`save`、`addOwner`、`discard`、`editOwner`、`removeOwner` |
| 外观与经历 | `persona.appearance` | `refresh`、`save`、`discard` |
| 表达方式 | `persona.expression` | `refresh`、`save`、`discard` |
| 上下文与记忆 | `persona.memory` | `refresh`、`save`、`memoryChats`、`clearMemory`、`discard` |
| 知识库 | `persona.knowledge` | `loadKnowledge`、`pickTarget`、`import`、`saveKnowledge`、`cancelEdit`、`editKnowledge`、`deleteKnowledge`、`changeScope` |
| 图库 | `stickers.gallery` | `refresh`、`recent`、`rescan`、`add`、`directory`、`createCategory`、`renameCategory`、`removeCategory`、`importPresets`、`match`、`importMeanings`、`exportMeanings`、`recognize`、`commonTags`、`categories`、`select`、`share`、`recognizeSelected`、`shareSelected`、`openCategory`、`openFolder`、`editImage`、`toggleImage`、`deleteImage`、`data` |
| 发送规则 | `stickers.rules` | `refresh`、`rescan`、`directory`、`pickDirectory`、`testSend`、`save`、`data`、`saveAndRefresh` |
| 表情包管理 | `stickers.packs` | `refresh`、`rescan`、`directory`、`importLocal`、`share`、`market`、`refreshPacks`、`refreshMarket`、`previewPack`、`togglePack`、`rebuildPack`、`uninstallPack` |
| 发送设置 | `voice.delivery` | `refresh`、`save` |
| 模型与音色 | `voice.model` | `refresh`、`models`、`voices`、`preview`、`save`、`checkKey`、`keyPage` |
| 声卡与测试 | `voice.devices` | `refresh`、`save`、`test`、`cancelTest`、`driver` |
| 评论助手 | `moments.assistant` | `refresh`、`pickContacts`、`loadComments`、`check`、`saveParameters`、`savePrompt`、`addContact`、`removeContact`、`regenerate`、`reviewReply`、`ignoreComment` |
| 主动评论 | `moments.proactive` | `refresh`、`targets`、`preview`、`saveSchedule`、`removeTarget` |
| 发表朋友圈 | `moments.publish` | `refresh`、`save`、`publish`、`imagesHappy`、`imagesCute`、`imagesAngry` |
| 本地缓存 | `moments.cache` | `refresh`、`read` |
| 手动互动 | `moments.interact` | `refresh`、`interact`、`copy` |
| 提醒列表 | `reminders.list` | `refresh`、`cancel` |
| 提醒规则 | `reminders.rules` | `refresh`、`save` |
| 日记 | `reminders.diary` | `refresh`、`save`、`generate`、`folder` |
| 主动搭话 | `reminders.care` | `refresh`、`save` |
| 群聊话题 | `reminders.group` | `refresh`、`pickGroups`、`save` |
| 微信账号 | `bridge.accounts` | `refresh`、`switchAccount`、`restart` |
| 账号与图片 | `bridge.compatibility` | `refresh`、`bind`、`save`、`data` |
| 后台发送 | `bridge.delivery` | `refresh`、`save` |
| 发言范围 | `bridge.scope` | `refresh`、`contacts` |
| 桥接控制台 | `bridge.console` | `refresh`、`pause`、`clear`、`copy`、`logFile` |
| 环境检查 | `diagnostics.checks` | `refresh`、`uia`、`loopback` |
| 日志 | `diagnostics.logs` | `refresh`、`export`、`clear`、`copy` |
| 运行环境 | `diagnostics.environment` | `refresh`、`data` |
| 维护 | `diagnostics.maintenance` | `refresh`、`backup`、`restore`、`reset` |
| 全部内容 | `plugins.overview` | `refresh`、`install`、`toggle`、`terms`、`discover`、`installed`、`details`、`manage`、`settings`、`toggleItem`、`uninstall`、`installFromMarket`、`favorite`、`discuss`、`rollback`、`document`、`clearSearch` |
| 功能插件 | `plugins.plugins` | `refresh`、`install`、`toggle`、`terms`、`discover`、`installed`、`details`、`manage`、`settings`、`toggleItem`、`uninstall`、`installFromMarket`、`favorite`、`discuss`、`document`、`clearSearch` |
| 人设包 | `plugins.personas` | `refresh`、`install`、`toggle`、`terms`、`discover`、`installed`、`details`、`managePersona`、`document`、`clearSearch` |
| 表情包 | `plugins.stickers` | `refresh`、`install`、`terms`、`discover`、`installed`、`details`、`manage`、`toggleItem`、`rebuild`、`uninstall`、`document`、`clearSearch` |
| 主题包 | `plugins.themes` | `refresh`、`install`、`terms`、`discover`、`installed`、`details`、`manage`、`uninstall`、`installFromMarket`、`favorite`、`discuss`、`rollback`、`document`、`clearSearch` |
| 切换主题 | `themes.installed` | `refresh`、`apply`、`restore`、`startup` |
| 内置外观 | `themes.builtin` | `refresh`、`restore`、`backdrop`、`clearBackdrop`、`save` |
| 聊天接口 | `settings.api.chat` | `refresh`、`test`、`save`、`defaults` |
| 看图接口 | `settings.api.vision` | `refresh`、`test`、`save`、`copyChat` |
| 语音识别 | `settings.api.voice` | `refresh`、`test`、`save` |
| 搜索接口 | `settings.api.search` | `refresh`、`test`、`save` |
| 管理员 | `settings.admin` | `refresh`、`save`、`clearAdmin` |
| 群聊设置 | `settings.advanced.group` | `refresh`、`save`、`defaults` |
| 微信与管道 | `settings.advanced.wechat` | `refresh`、`save`、`defaults` |
| 联网与链接 | `settings.advanced.web-links` | `refresh`、`save`、`defaults` |
| 对话设置 | `settings.advanced.conversation` | `refresh`、`save`、`defaults` |
| 服务与迁移 | `settings.advanced.runtime` | `refresh`、`importMemory`、`save`、`defaults` |
| 帮助与更新 | `settings.system` | `update`、`notices`、`tutorial`、`sponsor` |

## 回退

启动时传入 `--safe-mode` 可进入内置安全模式。新主题无法完成就绪握手时，可从「外观与主题」恢复已知可用的外观。SDK 1.0 的 `navigation.openNative` 仍为老主题保留。
