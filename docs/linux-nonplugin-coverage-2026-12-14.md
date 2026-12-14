# Linux 非插件功能覆盖核对

日期：2026-12-14。适用代码：`codex/linux-multi-mode-runtime` 当前工作树。
本文只核对非插件功能，不把接口测试、代码存在或合成数据测试写成真实账号通过。
真实消息证据单独记录在
[`linux-real-message-flow-2026-12-14.md`](linux-real-message-flow-2026-12-14.md)。

状态定义：

- `implemented`：当前 Linux 运行时确实有可调用的 owning source 和执行链。
- `incomplete`：只有占位、局部实现、平台拒绝或依赖未接入的环节。
- `unverified`：代码链存在，但没有真实 Linux 微信账号的端到端证据。

## 覆盖矩阵

| 功能 | 代码结论 | 真实账号结论 | owning source 与边界 |
| --- | --- | --- | --- |
| 入站文本 | `implemented` | `unverified`（只有文件传输助手的同账号同步） | `bridge_linux/daemon.py` 从只读 SQLCipher 快照读取会话；`database_message_actionable()` 只接受非本人的 `文本` 消息并投递 `/webhook/wechat`。本轮真实验证的是手机发给文件传输助手后，Linux 数据库看到同一账号的文本；没有验证其他联系人自动回复。 |
| 入站图片 | `incomplete` | 未验证 | `bridge_linux/db.py` 识别 `local_type=3`，`bridge_linux/messages.py` 只输出 `[image]` 占位；没有图片下载、媒体解包、视觉模型输入或原始附件传入 webhook 的 Linux 链路。 |
| 入站语音 | `incomplete` | 未验证 | `bridge_linux/db.py` 识别 `local_type=34`，`bridge_linux/messages.py` 只输出 `[voice]`；没有 ASR、音频下载或音频附件管线。发送端有真实语音提交能力，不能据此推导接收识别已实现。 |
| 入站表情 | `incomplete` | 未验证 | 类型映射包含 `47` / `11000` 到动画表情，但消息解析仍只有占位文本；没有原生收藏表情的 MD5、资源或 type 47 结构化入站。 |
| 联系人和群 @ | `incomplete` | 未验证 | 联系人同步在 `bridge_linux/daemon.py` 的 `sync_contacts()`，从只读投影推送 `/api/wechat/contacts/sync`。`bridge_linux/mentions.py` 有解析和格式化工具，但 daemon 实际只导入了 `format_group_reply()` 用于提醒文本；数据库消息 webhook 没有传结构化 `mentionedNames` 或可靠的 `at_me`。发给群时只是把 `@名字\u2005` 拼进文本，没有已验证的原生群 @ 提交和读回。 |
| 模型 API | `unverified` | 未验证 | `src/app.js` 创建共享 `DeepSeekClient`，`src/llm/client.js` 负责请求；`tools/remote-console/server.js` 可读写模型配置。Linux bridge 本身不实现模型协议。没有使用真实 API Key 跑一轮 Linux 入站消息到模型回复的端到端记录。 |
| 人设与记忆 | `implemented` | 账号无关，未做真实账号回归 | 共享内核在 `src/app.js`、`src/persona/`、`src/memory/`、`src/store` 中读取数据；Linux 路径由 `bridge_linux/paths.py` 的 `WHALE_DATA_HOME` 约定。`bridge_linux/backup.py` 会带上 `personas/`、`memory/`、`persona.json`、`store.json` 等。已做合成备份回归，未把这些数据与真实聊天正文混在一起验证。 |
| 主动消息 | `incomplete` | 未验证 | 内核有 `src/http/routes/care.js`、`src/services/care.js` 和 `src/services/careChat.js`，但 `bridge_linux/` 没有轮询 `/api/care/due`、生成主动消息或提交到 Linux 微信的执行器。Web 配置能保存主动搭话参数，不等于 Linux 会定时发起。 |
| 提醒 | `implemented`（文本） | 未验证 | `bridge_linux/daemon.py:process_due_reminders()` 从 `/api/reminders/due` 领取，创建 UI job，提交、回读 `/api/reminders/ack`；非文本 delivery 明确拒绝。真正执行仍依赖登录、目录解析、自动控制租约和微信前台。`tests/test_bridge_linux_reminder_delivery.py` 是合成行为测试，本轮没有真实到点提醒送达记录。 |
| 微信群和提醒 @ | `incomplete` | 未验证 | 提醒仅在 `item.chatType == group` 且有 `atName` 时调用 `bridge_linux/mentions.py:format_group_reply()`；这是文本前缀，不是已验证的原生成员选择。入站群 @ 的结构化数据没有接入 webhook。 |
| 微信朋友圈 | `incomplete` | 未验证 | `bridge_linux/capabilities.py` 将朋友圈标为 `backend-only`；`bridge_linux/` 没有朋友圈导航、读取、互动或发表执行器。`tools/remote-console/server.js` 在 Linux 模式返回 `available:false`，并拒绝读取、点赞、评论、发表、自动读取和定时发表。 |
| 原生微信收藏表情 | `incomplete` | 未验证 | 当前 `src/adapters/stickers.js` 是本地图片图库；`bridge_linux/daemon.py:process_sticker_queue()` 通过 `ImageClipboardSender` 粘贴文件并读回图片/动画表情类型，没有打开微信 Custom Stickers 面板、读取原生收藏顺序、按 MD5 选图或验证 type 47。粘贴 GIF/PNG 不能等同于原生收藏表情。 |
| 备份与恢复 | `implemented` | 账号无关，未做真实账号回归 | `bridge_linux/backup.py` 有脱敏创建、清单 SHA-256、预检、确认恢复、符号链接/逃逸拒绝、回滚和 `autoSend:false`；`bridge_linux/supervisor.py` 在恢复前停止 kernel/bridge，恢复后要求恢复检查。备份包含手动图库、分类元数据、`收集的表情包/`、`sticker-collected/`；`config.sticker.dir` 为 `data/...` 时也纳入。默认只允许操作 `WHALE_DATA_HOME` 内归档，数据目录外的自定义图库不归档。 |
| 账号切换 | `incomplete` | 未验证 | `src/http/routes/wechat.js` 保存 `wechat.account`，`tools/remote-console/server.js` 在 Linux 下随后请求 `restart-bridge`；`bridge_linux/supervisor.py` 能重启受管 bridge，但没有多账号登录、切换微信客户端会话、确认新账号登录和切换后全链回读的完整流程。`tests/wechat-linux-accounts.test.js` 覆盖目录扫描，不等于多账号切换。 |
| 远程控制 | `implemented` | 通过（文件传输助手范围） | `tools/remote-console/server.js` 使用配对 token、Bearer、来源/CSRF 检查和独立回环端口；`tools/remote-console/linux-adapter.js` 只开放白名单 runtime 动作；`tools/remote-console/desktop-proxy.js` 提供微信画面代理。真实文档已记录单端口配对、headless 管理、浏览器画面打开/关闭和恢复检查；未验证公网反代、多用户并发和短信/其他认证。 |

## 入站媒体的关键区别

当前 Linux 读库能识别消息类型，但不能把媒体变成可处理的附件：

1. `bridge_linux/db.py` 将 `1/3/34/47/49` 等类型映射成文本、图片、语音、动画表情、卡片等显示名。
2. `bridge_linux/messages.py:friendly_message_text()` 对媒体返回 `[image]`、`[voice]`、`[sticker]`、`[attachment]`。
3. `bridge_linux/daemon.py` 把这些占位文本放进 webhook payload，且 `database_message_actionable()` 只允许 `文本` 类型进入回复决策。

因此：

- 文字入站可以有完整回执链；
- 图片、语音、表情目前是“能读到类型”，不是“能把媒体交给模型/记忆/自动回复”；
- 接收端图片理解、语音 ASR、表情收库均不能写成 Linux 已实现。

## 手动表情包上传路径

用户可在 Linux 管理页「表情包」中手动维护本地图片图库。这是当前唯一明确可用的表情包管理路径：

1. 确认统一功能开关 `stickers` 已开启；关闭时 `src/adapters/stickers.js` 不读取图库。
2. 进入管理页的表情包分类，选择内置分类，或新建自定义分类。
3. 上传 `PNG`、`GIF`、`JPG/JPEG` 或 `WebP`，一次 1 到 5 张，单张不超过 4 MiB；服务端会校验 base64、真实文件头、扩展名和尺寸。
4. 文件默认写入 `data/stickers/<分类>/`。Linux 使用 `WHALE_DATA_HOME` / XDG 数据目录；`config.sticker.dir` 写成 `data/...` 时会解析到该数据目录。Linux 管理页不提供目录编辑和打开宿主文件夹。
5. 预览通过受控 `/console/sticker-image` 读取，不把安装目录暴露给手机。
6. “排队测试发送”只是把本地图片排入宿主发送队列。真正到达微信还要求内核、bridge、登录账号、`wechat.linuxSendEnabled`、目标会话和控制租约均可用，并以数据库新增本人消息回读确认。

当前限制：

- Linux 管理页关闭自动收集收到的表情包；`sticker.collectReceived` 只能在兼容 Windows 的设置链路使用。
- 打开总目录、打开收集目录在 Linux 被明确拒绝。
- 自定义分类文件由 `sticker-categories.json` / `sticker-categories.ignore.json` 维护，目录是事实来源。
- 默认图库、分类文件和收集目录可进入便携备份；数据根目录外的自定义图库不会进入备份。

## 原生微信收藏表情参考实现与复用成本

已只读查看本机参考仓库
`C:/Users/21371/Documents/PYTTON/whalegirl-linux`，提交
`036a604`。其原生收藏链位于 `deploy/chat_select_linux.py`：

- `collect_native_sticker()`：要求入站 `type=47`、`localId`、`serverId`、`md5` 一致，右键消息，点击精确 `Add Sticker`，再确认收藏库出现同一 MD5；不选转发、删除或发送格。
- `ensure_favorite_panel()`：打开 `Custom Stickers` 页签；工具栏缺节点时才使用 `Alt+E`，并且只把 `Alt+E` 当打开面板，不当作发送动作。
- `_send_native_sticker()`：从原生收藏顺序按 MD5 定位虚拟化网格，处理滚动、对象回收、页锚点、网格校准、面板重建和点击前 MD5 顺序复核。
- `await_sticker_local()`：点击后读本地消息，成功必须同时满足本人、新消息、`type=47` 和同 MD5；粘贴图片产生的 type 3 不能算原生收藏表情成功。

这不是把现有 `ImageClipboardSender` 改一个扩展名就能复用的功能。迁移到本仓库至少需要：

1. 增加原生收藏清单读取 API（稳定 MD5 顺序、收藏媒体和本地消息查询）。
2. 增加 Custom Stickers 面板与 `Add Sticker` 菜单的 AT-SPI 定位，复用本仓库的 D-Bus/AT-SPI 会话和前台/目标守卫。
3. 增加虚拟化网格定位、对象失效重绑定、滚动锚点和点击前 MD5 再校验。
4. 增加原生收藏表情的持久化目录、分类、候选/启用/禁用和备份格式；不能把 `data/stickers` 的本地图片直接冒充原生收藏。
5. 做真实账号验证：入站收藏、手动添加、原生发送、type 47 + MD5 回读、重启持久化，以及目标切换时的拒绝路径。

参考仓库已有较完整的现场实现，但耦合其 `/stickers`、`/messages` 原生辅助接口、`native_ref` 树读取和独立定位缓存。当前仓库没有这些 owning API，直接复制会让 Linux bridge 多出一套未验证的 UI 驱动；建议先在父分支补齐原生收藏适配边界，再以单次、文件传输助手、无自动发送的真实测试逐步接入。

## 当前真实账号证据边界

根据
[`linux-real-message-flow-2026-12-14.md`](linux-real-message-flow-2026-12-14.md)，
本轮已经验证：

- headless 真实登录、文件传输助手文字/图片/语音的本人提交和数据库回读；
- 手机发给文件传输助手的同账号文本同步；
- 浏览器画面版复用同一账号卷、正式 bridge 快照下的文字/图片/语音；
- 单端口配对、画面打开/关闭、控制释放与恢复检查；
- Docker 正常停止和原生包的可启动性。

尚未通过真实账号验证：

- 其他联系人入站和双向自动回复；
- 群聊 @、原生群成员选择；
- 真实模型 API 调用；
- 主动搭话实际发送；
- 到点提醒实际送达；
- 朋友圈读取、互动、发表和自动任务；
- 原生微信收藏表情的添加、复用和 type 47 回读；
- 多账号切换、断网恢复和长时间稳定性。

代码测试、接口测试和 Docker 合成数据只能证明对应边界内的行为；不能把上表外推为“Linux 全部非插件功能已通过真实账号验收”。
