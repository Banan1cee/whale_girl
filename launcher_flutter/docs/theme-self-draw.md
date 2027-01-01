# 自己绘制鲸鲸界面

适用 Windows 4.10.0 配套启动器、主题 schema 1 和 SDK 1.1.0。SDK 1.1 的扩展按能力检测。完整主题、局部启动页、外观配色分别选择所需接口。主题决定页面层级、控件、字体、状态管理和动效库。宿主提供稳定的业务请求、校验、确认框和原生恢复入口。

## 十分钟跑通第一个分区

先改一处看得见的内容。用 `selfdraw` 新建工程后，打开 `ui/app.js`。在 `render` 里改分区标题和操作顺序，在 `status` 里改启动反馈。公共的握手、导航、过期请求取消和原生编辑器调用已经放进 `ui/host.js`。这些文件是可替换的示例，SDK 不限定目录和布局。

Windows 4.10 配套版中，选择主题后直接使用清单声明的能力。无需逐项授权。调用写入、窗口操作或页面命令时，从用户的点击或键盘操作直接发起。一次输入对应一次请求，批量保存使用字段补丁。预加载、后台页面、过期页面和定时任务不能代替用户操作，遇到 `USER_ACTION_REQUIRED` 等待用户再次操作，不自动重试。已选中的有效条目会直接调用原版按钮，缺少目标时宿主提供选择器。删除、取消提醒、重启内核、覆盖未保存的人设及安装功能插件仍保留原版的业务确认。新建定时提醒会核对收件人、内容和发送时间。

在启动器源码仓库或插件市场作者工具根目录使用 Node.js 22 及以上版本。新建目录名会成为主题 ID。以下命令不需要安装 npm 依赖。

~~~sh
node scripts/theme-dev.js init my-desk selfdraw
cd my-desk
node .whale-dev/theme-dev.js list 写日记时间
node .whale-dev/theme-dev.js locate . reminders.diary
node .whale-dev/theme-dev.js inspect reminders.diary
node .whale-dev/theme-dev.js dialogs routes
node .whale-dev/theme-dev.js serve . 4173
~~~

浏览器打开本机预览地址。修改 `ui/index.html`、`ui/style.css` 和 `ui/app.js`，刷新查看。预览只使用模拟数据，可用 `whalePreview.setRuntime({running:true,ready:true})` 演示状态。新终端进入同一目录，运行以下命令。

~~~sh
node .whale-dev/theme-dev.js validate .
node .whale-dev/theme-dev.js pack . ../my-desk.zip
~~~

`.whale-dev/` 内含目录、类型、预览 SDK 和本指南，均不打进 ZIP。发布前更换名称、作者和版本，核对权限和第三方许可。用插件市场安装、更新或移除包，在「外观与主题」切换完整主题、恢复原生外观或独立选择下次启动动画。

## 找到要修改的页面

在工程目录运行 `node .whale-dev/theme-dev.js locate . diagnostics.checks`。返回的 `edit` 是本工程的修改入口，`shared` 是相关的共用文件。命令还列出分区权限、操作、执行路径和可编辑字段。工具只读取已声明资源，不执行主题脚本。自定义目录无法识别分区时，会给出清单里的页面入口。

修改启动按钮时，先用 `node .whale-dev/theme-dev.js list 启动鲸鲸` 找到工作台和诊断页，再用 `node .whale-dev/theme-dev.js locate . status.overview` 查看工作台。结果中的 `start.declared` 表示该主题是否声明了 `runtime.control`。检查宿主能力后，在可见按钮的点击事件中调用 `whale.runtime.start()`。启动不属于分区命令，不能传给 `features.run`。

玻璃构成的首页和“运行概览”各有一个启动入口。改工作台首页时看 `homeButton`。控件在 `ui/index.html` 的 `#power`，点击和忙碌状态在 `ui/app.js`，样式在 `ui/style.css`，按钮文字在 `ui/runtime.js`，运行中的操作菜单在 `ui/controls.js`。改“运行概览”分区时看 `edit` 和 `shared`。自定义工程没有对应控件时，不会列出这个首页入口。

| 想改的内容 | 玻璃构成中的位置 |
| --- | --- |
| 环境检查页面有哪些操作 | `ui/pages/diagnostics.js` |
| 工作台和环境检查怎样解释启动进度 | `ui/runtime.js` 和 `ui/runtime.css` |
| 主题与启动动画的选择、玻璃偏好 | `ui/pages/themes.js` |
| 主题文件下载、卸载 | `ui/pages/plugins.js` |
| 人设分区的字段与操作 | `ui/pages/persona.js` |

每个页面可独立声明 `sections`、`load` 和 `render`。主操作和正文中的操作只放一次。由页面自行绘制的操作可列入示例中的 `handled`，仍要接上原有命令或编辑器。消息计数在内核就绪后再展示。未知心跳、未检测和明确失败要区分。

预览使用样例数据。交付前在 Windows 4.10 的可见窗口里单击原来的入口，记录实际显示的文字、切换后正文、失败反馈和重启后的选择。不要新增测试按钮、直接调用回调或用脚本合成网页点击代替桌面验收。涉及账号或不可撤销的操作，单独记录实际验证范围。

## 展示启动进度

用 `whale.runtime.getStatus()` 读取首帧，此后监听 `runtime.changed`。忙碌时可选的 `operation` 为 `starting` 或 `stopping`。依次检查 `running`、`ready`、`bridgeConnected` 和 `wechatConnected`，避免刚创建进程就显示微信已连接。没有消息计数时不要补零，心跳年龄小于零表示未收到有效心跳。

启动受阻时 `startupIssue` 仅给出原因码。可以引导检查更新（`updateRequired`）、另一个窗口（`otherWindow`）、缺失文件（`incomplete`）、记忆转换（`memory`）、本机通信（`pipe`）、微信桥接（`bridge`）或日志（`blocked`、`timeout`、`exited`、`unverified`、`failed`）。字段缺失时按连接状态展示。端口重试沿用宿主返回的可用操作及风险确认。

下面的三行只在本地浏览器预览中逐行运行，可检查等待、失败和恢复时的文案。不会启动内核。

~~~js
whalePreview.setRuntime({busy:true,operation:'starting',running:false,ready:false})
whalePreview.setRuntime({busy:false,startupIssue:'incomplete'})
whalePreview.setRuntime({running:true,ready:true,bridgeConnected:true,wechatConnected:true})
~~~

| 起点 | 适合的需求 |
| --- | --- |
| `selfdraw` | 只从分区数据和动作开始，自行布局和绘制 |
| `workspace` | 自编排导航、菜单和工具栏，复用宿主编辑控件 |
| `whalehaus` | 查看 11 个页面、54 个分区的完整实践，包含独立液态玻璃素材和人物 |
| `startup` | 只替换加载画面。与用户选择的完整主题相互独立 |
| `dialog` | 只修改全局弹窗，保留内置页面的明暗模式、强调色和背景设置 |
| `full`、`light`、`minimal`、`partial`、`color` | 一般 HTML、局部页面或配色主题 |

## 全局弹窗

只改样式时，把 `dialog` 写进 `theme.json`。配色包、局部主题、完整主题都能用。无需申请单独的弹窗权限。从下面示例复制 `dialog` 到现有包，或将整个示例保存为单独的 JSON 后在插件市场本地导入。制作 ZIP 时，将 `plugin.json` 的 `minAppVersion` 设为 `4.10.0`。要从独立模板开始，请在启动器仓库运行 `node scripts/theme-dev.js init my-dialog dialog`，进入 `my-dialog` 后运行 `node .whale-dev/theme-dev.js serve . 4173`。预览页支持切换明暗、编辑标题并打开五类示例弹窗。独立包与完整主题占用同一个主题选择位。想保留自绘页面时，请把 `dialog` 合入自绘主题。

~~~json
{
  "schema": 1,
  "id": "evening-dialog",
  "name": "夜航",
  "dialog": {
    "surface": "#241A4B",
    "surfaceEnd": "#49305E",
    "border": "#F4D595",
    "borderStyle": "double",
    "borderWidth": 4,
    "corner": 12,
    "barrier": "#140D44",
    "barrierOpacity": 0.34,
    "shadow": "#BE84FF",
    "shadowOpacity": 0.28,
    "padding": 24,
    "motion": "slideUp",
    "duration": 190,
    "title": {"icon": "star", "iconColor": "#FFE19A", "color": "#F6F9FF", "size": 25},
    "body": {"size": 15, "color": "#F0E8FF", "lineHeight": 1.62},
    "input": {"surface": "#241A4B", "color": "#F0E8FF", "focus": "#FFE19A"},
    "button": {"corner": 10, "height": 40, "padding": 16, "size": 13, "weight": 600},
    "confirm": {"surface": "#FFE19A", "color": "#321E36", "icon": "next", "iconPosition": "end", "borderWidth": 0},
    "cancel": {"surface": "#241A4B", "color": "#E9DBFF", "border": "#E9DBFF", "borderStyle": "dashed"},
    "danger": {"surface": "#A4262C", "color": "#FFFFFF", "icon": "warning"},
    "variants": {
      "prompt": {"title": {"icon": "edit"}, "confirm": {"text": "保存"}},
      "update": {"actions": {"下载完整包": {"text": "完整下载", "icon": "download"}}}
    },
    "byTitle": {
      "新建工作区": {
        "title": {"text": "{text} · 夜航"},
        "confirm": {"text": "创建"},
        "cancel": {"text": "稍后"},
        "actionAlign": "start"
      }
    }
  }
}
~~~

- `surface`、`surfaceEnd`、`angle`、`opacity`、`blur` 控制材质。`borderStyle` 支持实线、隐藏、双线、虚线和点线。`stripe`、`anchor`、`stripeWidth` 设侧边色带。`header`、`footer` 分别设置顶栏与底栏的背景、圆角、内边距和边框。
- `title`、`body`、`caption` 分别作用于标题、正文和辅助文字，`input` 管输入框，`menu` 管下拉菜单。标题、正文、按钮的 `text` 可以包含 `{text}` 来引用原文。`labels` 可将指定的原始按钮名、标签和输入提示映射到新文本。宿主原有操作对象、关键风险和业务正文始终保留，脚本不会收到这些内容。
- 业务弹窗里的 `controls` 复用宿主的控件尺寸范围。可单独指定 `checkbox`、`dropdown`、`slider`、`chip`、`switch` 和 `progress`。例如 `"controls":{"checkbox":{"style":"switch","size":20},"slider":{"trackHeight":6}}`。普通页面的控件不受影响。
- `button` 是通用按钮样式。`confirm`、`cancel`、`danger` 按职责覆盖。`actions` 用原始按钮名或选项 ID 指定单个按钮，可改文字、字体、图标及左右位置、颜色、边框、尺寸、悬停、按下、焦点和禁用态。布局 `wrap` 自动换行，`row` 等宽，`stack` 纵向。`reverse` 只反转显示顺序，点击仍返回原始结果。
- 覆盖按字段合并，依次使用全局、`dark`、`variants[id]`、`dark.variants[id]`、`byTitle[原标题]`、`dark.byTitle[原标题]`。`byTitle` 匹配弹窗打开时的原标题。比如更新窗口使用「检查更新」，获取到版本号后仍沿用同一条规则。推荐用稳定的 `variants` 定制业务窗口。桥接名单标题栏的关闭按钮可用 `actions.close` 单独设置。变体和标题条目不能再嵌套覆盖组。单次请求的 `style` 在上述规则之后生效。
- 颜色可填 `#RRGGBB` 或 `#AARRGGBB`，正文和按钮前景色与背景色的对比度至少为 4.5。`theme.json` 上限 64 KiB。`variants`、`byTitle`、`actions` 每组最多 64 项，`labels` 最多 96 项。尺寸范围、字体和图标见命令输出。宿主会为短窗口收紧留白，为减少动态效果和高对比度设置提供回退。

~~~sh
node .whale-dev/theme-dev.js dialogs routes
node .whale-dev/theme-dev.js dialogs style
node .whale-dev/theme-dev.js dialogs button
node .whale-dev/theme-dev.js dialogs input
node .whale-dev/theme-dev.js validate .
~~~

### 在玻璃构成中调整单个窗口

打开「外观与主题 → 玻璃与动效 → 自定义弹窗」。先在「应用到」里选全部弹窗、窗口类型或按原标题匹配。文字页可以直接写标题和正文，使用 `{text}` 带入原文。点「高级」调整菜单、输入框、动效、遮罩或其他控件。只改一个按钮时，选择「指定按钮」，输入原名或 ID，再调整显示文字和图标。举例来说，把「另存为预设」下的「存为副本」换成「创建副本」，别的窗口仍然使用原名。

每个属性可单独还原。选择指定范围后点「还原此窗口」仅清除此范围，选择全部弹窗后点「恢复默认」清除当前明暗方案的草稿。只有「保存样式」才应用更改。专用窗口的业务内容和系统控件以真实宿主为准，样式预览不会执行任何业务操作。

### 交互页主动打开弹窗

等主题激活之后再获取能力。从用户操作直接调用，不需要再包一层主题授权。SDK 只返回本次请求的结果。弹窗保留宿主原有回调、校验和取消路径。系统文件选择器、托盘菜单和操作系统权限提示由系统绘制。

~~~js
const caps = await whale.capabilities.get();
if (caps.dialogStyle) {
  const defaults = whale.dialogs.defaults('prompt', false);
  if (whale.dialogs.catalog && whale.dialogs.resolve) {
    const schema = await whale.dialogs.catalog();
    // 仅在打开编辑器时查询一次。拖动滑杆时只在页面内计算样式。
    const draft = {dark: false, style: {confirm: {corner: 14}}};
    const preview = whale.dialogs.resolve(draft, 'prompt', '修改名称');
    console.log(schema.button.corner, preview.confirm.corner);
  }
  await whale.dialogs.configure({
    dark: false, still: matchMedia('(prefers-reduced-motion: reduce)').matches,
    style: {layout: 'row', confirm: {corner: 14}}
  });
  const effective = await whale.dialogs.get('prompt', '修改名称');
  // defaults 来自包内声明，effective.style 已叠加这次会话的覆盖。
}
if (caps.dialogs) {
  document.querySelector('#rename').onclick = async () => {
    const name = await whale.dialogs.prompt({
      title: '修改名称', label: '新名称', initial: '鲸鲸', maxLength: 60,
      confirm: '保存', cancel: '返回',
      style: {confirm: {icon: 'save'}, title: {icon: 'edit'}}
    });
    if (name !== null) document.querySelector('#displayName').textContent = name;
  };
}
~~~

| 接口 | 参数与结果 |
| --- | --- |
| `dialogs.alert` | 传 `{title, message?, confirm?}`。按钮返回 `true`，直接关闭返回 `null` |
| `dialogs.confirm` | 另可传 `cancel` 和 `danger`，结果为 `true` 或 `false` |
| `dialogs.prompt` | 必填 `title` 和 `label`，支持 `initial`、`maxLength` 和按钮名，返回去除首尾空白的文本或 `null` |
| `dialogs.choice` | 传 `title`、可选 `message`、`cancel` 和 1–8 个 `actions`。选项形如 `{id: 'save', label: '存为副本', role: 'confirm'}`。返回选项 ID 或 `null` |
| `dialogs.show` | 内含 `kind` 的通用入口，取值为上面四种方法名 |
| `dialogs.catalog` | 激活后无参数调用，返回窗口标识、样式组、枚举、范围和最低版本。可用它生成选择器 |
| `dialogs.resolve` | `resolve(options, variant?, title?)` 按包内值和传入的草稿在本地计算样式，不应用或保存。请用 `configure` 提交校验 |
| `dialogs.configure` | 用 `{dark?, still?, solid?, style?}` 整体替换会话偏好。省略参数恢复包内值。切换主题后清空。需要跨启动保存时在自己的 `storage` 里保存并在激活后重新配置 |
| `dialogs.get` 和 `dialogs.defaults` | 前者异步返回当前偏好，后者同步读取包内样式。无参数读取整个样式树。按 `get(variant, title?)` 或 `defaults(variant, dark?, title?)` 取解析后的样式 |
| `dialogs.decorate` | `decorate(element, variant?, dark?, style?, baseOnly?)` 把共用外观应用到自绘 HTML，返回原元素。草稿预览可将 `baseOnly` 设为 `true` 跳过已保存的会话样式。事件、布局和显示时机由作者掌握 |

四类主动弹窗可传 `variant` 和 `style`。标题最多 120 字符，消息最多 4096，输入提示最多 100，输入上限默认 160、最高 2048。按钮文案最多 40。选项 ID 和自定义变体 ID 以英文字母开头，后续可用英文字母、数字、点、下划线或连字符，总长最多 64。选项职责为 `button`、`confirm` 或 `danger`。同一时刻只处理一次交互，遇到 `BUSY` 等现有操作结束，`INVALID_PARAMS` 检查字段和值，`THEME_INACTIVE` 停止更新已离开的页面。用户取消后不要继续提交。

需要自由排版时，使用自己的 HTML、CSS、动画和 `<dialog>`。给头部、标题、正文和底部分别加 `data-whale-header`、`data-whale-title`、`data-whale-body`、`data-whale-footer`，按钮加 `data-whale-role="confirm"` 等角色。先调用 `whale.dialogs.decorate(node, 'editor')`，再 `node.showModal()`。按钮换名不影响事件绑定。若内容稍后才加载，更新完成后再次调用。浏览器预览使用模拟数据和 HTML，不能代替宿主业务验收。内置项目 `ui/dialog-studio.js` 演示了如何编辑、预览和恢复样式。

## 生命周期和渲染同步

1. HTML 声明入口及相对资源。宿主单独执行 `ui.script` 一次。用 `await whale.ready()` 等待桥接。预载时用 `runtime.getStatus()`、`navigation.getCurrent()` 绘制只读外壳。先保留可读的空状态，避免白屏。
2. 调用 `await whale.theme.ready(whale.theme.presented ? {deferPresentation:true} : {})`。等激活完成再查 `await whale.capabilities.get()`，预载阶段多项业务能力尚不可用。检查 `pageModels`、`whale.pages?.describe` 和 `whale.render?.createStage`。能力不齐时提示版本并提供恢复入口。
3. `features.list()` 取得目录，按实际业务选择页面。首屏内容和布局可用后调用一次 `await whale.theme.presented?.()`。无需等动画播完或请求所有远程数据。启动插画、GIF 与视频可以继续循环到宿主就绪。
4. 订阅 `navigation.changed`、`runtime.changed` 等所需事件。避免把自己发起的导航再发一遍。页面隐藏时暂停重任务，退出时取消订阅、计时器和旧事务。离开自绘模式时 `await whale.pages.leave()`。恢复原生入口可连接 `whale.navigation.openNative('themes')`。

只用 `features.embed` 就可在 Windows 完整 HTML 主题读取功能目录。某个分区的业务摘要和条目由对应读取权限控制。未获授权时允许返回空集合。执行命令还要 `features.invoke`。在用户选择主页面后，先 `await whale.navigation.navigate(entry.page)` 再读取当前页。下面的例子假定已经选中该主页面。

~~~js
const stage = whale.render.createStage()
let previous
async function show(id, draw) {
  previous?.abort()
  previous = new AbortController()
  const { signal } = previous
  const tx = stage.begin()
  try {
    await tx.prepare(id, {
      signal,
      load: entry => whale.pages.describe(entry.id, { signal })
    })
    tx.commit(({entry, data}) => draw(entry.label, data))
  } catch (error) {
    tx.cancel()
    if (!signal.aborted && error.code !== 'FEATURE_CANCELLED') throw error
  }
}
~~~

`begin()` 只保留最新一次待提交的选择。一次事务只做一次 `prepare`，在同步的 `commit` 中替换 DOM。回调里的副作用不会自动回滚，准备阶段只做读取和组装。需要单独准备内容时可用 `whale.pages.prepare(id, {load, signal})`，随后调用返回值的 `activate((entry,data) => ...)` 和 `release()`。预取仅限公开资源和已授权的当前页数据。不要预取隐藏页、传递原始配置或缓存跨账号数据。多个舞台可以独立取消，宿主仍只激活一个业务分区。

## 安全地绘制和编辑

`pages.describe` 返回 `id`、`loading`、`summary`、`items` 和 `actions`。标题、用户名称和条目使用 `textContent`。加载中可保留占位，有限次重读当前分区。存在本地草稿时先确认归属，避免轮询覆盖用户输入。调试时用 `list` 搜索路径、中文按钮或命令，`inspect <分区 ID>` 查看读取权限、操作路径和字段。目录中 290 组按钮文案取自空账号示例，始终使用当前 `actions` 的 `label` 和 `enabled`。

~~~js
async function perform(model, command, item) {
  if (!command.enabled) return
  if (command.editor) {
    const editor = await whale.features.run(model.id, command.action)
    await editor.closed
  } else {
    await whale.pages.execute(model.id, command.action, item?.id)
  }
  return whale.pages.describe(model.id)
}
~~~

- 只有支持指定条目的命令才传第三个参数。使用当前列表公开的 ID。缺省时由宿主提供选择。执行前宿主重新核对页面、权限和目标。主题、插件和图片 ID 不能替代本地路径。命令完成后刷新状态，外部服务结果以业务记录为准。
- `themes.installed#apply` 选完整主题，`themes.installed#startup` 选独立启动页。`stickers.gallery#recent` 可打开最近发图。声明 `stickers.read` 与 `stickers.preview` 后检查 `stickersPreview`，由 `stickers.list()` 提供 ID。按可见区域每批 1–8 个不同的 ID 调用 `stickers.thumbnails(ids)`，返回以 ID 为键的 PNG 数据地址，最长边 96 像素，缺图用占位。
- `settings.describe(id)` 提供该分区的字段说明，包括提示、显示条件和可选项。78 个目录字段中有 32 个标记 `direct`，可通过 `settings.readFields(paths)`、`settings.updateFields(patch)` 读取和提交差异。分别申请 `settings.fields.read` 和 `settings.fields.write`。其余用 `settings.openField(path)`，密钥由受保护的宿主编辑器处理。
- 另有 8 个业务分区的 39 项可用 `pages.fields(id)` 读取，`pages.update(id,patch)` 逐组提交。先取目录中 `permission` 对应的业务读取权限和 `settings.fields.read`。写入再申请 `features.invoke`、`settings.fields.write` 和 `pageFields.write` 对应业务权限。只传本次用户更改的键，保持枚举原类型、时间格式和数值范围。宿主验证并保存。失败时保留草稿。
- 需要整套编辑器时用 `features.open(id)`，等待句柄的 `closed` 后再读取分区。不可把敏感字段、文件选择器、安装确认或权限确认转成网页私自提交。若缺少通用能力，应在宿主补权限、类型、预览和测试，再让主题调用。

## 原生表单、动效与诊断

使用宿主表单时先结束自绘文档，在稳定、可测量的空元素内调用 `features.mount(slot,id)`。也可用 `const pending = await whale.features.prepare(slot,id)` 预排后 `const panel = await pending.commit(() => stillCurrent)`。取消则调用 `await pending.cancel()`。短暂停用用 `panel.freeze?.()` 和 `panel.resume?.()`，按顺序等待完成。结束后 `await panel.dispose()`。自绘文档、受保护弹窗和常驻业务表单不并发占用同一宿主区域。系统栏 `features.toolbar` 是可选独立区域。

按主题需要使用 CSS、Web Animations、随包提供的库或 `whale.features.animate?.(draw,{ms:320,fps:120})`。最后一种方法返回取消函数，进度为 0 到 1，整数目标为 30–480 帧每秒。显示刷新率、系统调度、节能策略和渲染成本共同决定实际帧率。支持减少动态效果，避免每帧跨桥发坐标、重采样大背景或截图整窗。其他主题不会加载玻璃构成的动效。

只在诊断时调用 `const measurement = whale.performance?.getMetrics(1500)`，操作后再 `await measurement`。窗口为 250–3000 毫秒，一次一个。检查网页间隔的 `webP95Ms`、`webP99Ms`、`webMaxMs`，Flutter 的 `buildP95Ms` 与 `rasterP95Ms`，输入排队、跨桥及挂载看 `inputP95Ms`、`bridgeP95Ms` 和 `mountP95Ms`。同时检查 `webIntervals`、`frames`、`inputs`、`bridgeCalls` 和 `mounts`。无样本、浏览器模拟数据和目标帧率都不能证明显示器实际输出。验收至少覆盖快速切换、尺寸变化、反向点击、保存失败、用户取消和恢复原生外观。
