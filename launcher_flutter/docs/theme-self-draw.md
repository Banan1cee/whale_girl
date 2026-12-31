# 自己绘制鲸鲸界面

适用 Windows 4.10.0 配套启动器、主题 schema 1 和 SDK 1.1.0。SDK 1.1 的扩展按能力检测。完整主题、局部启动页、外观配色分别选择所需接口。主题决定页面层级、控件、字体、状态管理和动效库。宿主提供稳定的业务请求、校验、确认框和原生恢复入口。

## 十分钟跑通第一个分区

Windows 4.10 配套版中，选择主题后直接使用清单声明的能力。无需逐项授权。调用写入、窗口操作或页面命令时，从用户的点击或键盘操作直接发起。一次输入对应一次请求，批量保存使用字段补丁。预加载、后台页面、过期页面和定时任务不能代替用户操作，遇到 `USER_ACTION_REQUIRED` 等待用户再次操作，不自动重试。已选中的有效条目会直接调用原版按钮，缺少目标时宿主提供选择器。删除、取消提醒、重启内核、覆盖未保存的人设及安装功能插件仍保留原版的业务确认。新建定时提醒会核对收件人、内容和发送时间。

在启动器源码仓库或插件市场作者工具根目录使用 Node.js 22 及以上版本。新建目录名会成为主题 ID。以下命令不需要安装 npm 依赖。

~~~sh
node scripts/theme-dev.js init my-desk selfdraw
cd my-desk
node .whale-dev/theme-dev.js list 写日记时间
node .whale-dev/theme-dev.js inspect reminders.diary
node .whale-dev/theme-dev.js serve . 4173
~~~

浏览器打开本机预览地址。修改 `ui/index.html`、`ui/style.css` 和 `ui/app.js`，刷新查看。预览只使用模拟数据，可用 `whalePreview.setRuntime({running:true,ready:true})` 演示状态。新终端进入同一目录，运行以下命令。

~~~sh
node .whale-dev/theme-dev.js validate .
node .whale-dev/theme-dev.js pack . ../my-desk.zip
~~~

`.whale-dev/` 内含目录、类型、预览 SDK 和本指南，均不打进 ZIP。发布前更换名称、作者和版本，核对权限和第三方许可。用插件市场安装、更新或移除包，在「外观与主题」切换完整主题、恢复原生外观或独立选择下次启动动画。

| 起点 | 适合的需求 |
| --- | --- |
| `selfdraw` | 只从分区数据和动作开始，自行布局和绘制 |
| `workspace` | 自编排导航、菜单和工具栏，复用宿主编辑控件 |
| `whalehaus` | 查看 11 个页面、54 个分区的完整实践，包含独立液态玻璃素材和人物 |
| `startup` | 只替换加载画面。与用户选择的完整主题相互独立 |
| `full`、`light`、`minimal`、`partial`、`color` | 一般 HTML、局部页面或配色主题 |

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
