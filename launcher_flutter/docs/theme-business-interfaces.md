# 业务页面与主题接口映射

此表按 Flutter 十个业务页面盘点，既有入口以 `lib/ui/pages/`、`LauncherAppController`、`LauncherApi` 和平台宿主为依据。标为建议的接口名及权限尚未实现，不能据此向真实宿主调用。所有页面已可通过 `whale.navigation.openNative(page)` 打开原生实现。

| 页面 | 现有主要操作与宿主入口 | 已实现的主题能力 | 待实现 SDK 与权限建议 |
|---|---|---|---|
| status 首页 | `snapshot`、`refreshStatus()`、`startAll/stopAll/restartAll()`，`api.recent()`，`GET /api/care/due` | `runtime.getStatus/start/stop/restart`、`runtime.changed`，控制需 `runtime.control` 和逐次原生确认 | 最近活动的脱敏汇总 `activity.summary`，应另立读取权限，避免返回聊天正文 |
| persona 人设 | `personPresets()`、`GET/POST /api/persona`、`POST /api/persona/preset`，预设 save/rename/delete、导入导出、`/api/memory/chats` | 独立 `ThemePersonaService.list/select` 已实现，通信桥接以 SDK 操作文档为准。只投影 id/name，需 `persona.read/write` | 完整编辑、预设管理、导入导出和记忆管理待实现。人设正文与联系人信息另做最小字段设计 |
| stickers 表情包 | `stickersStatus()`、`savePatch()`、`/api/stickers/rescan`、`test` 及页面的资源管理 endpoint | `stickers.getStatus/list/rescan`，需 `stickers.read/write`；分类、逻辑条目和有限标签，重扫逐次原生确认 | 缩略图、完整资源管理和发送测试待实现；不返回任意本地路径 |
| voice 语音 | `VoiceHost.call(load/save/action)`，`handlePhoneAction('voice-install-driver')`，平台声音与驱动能力 | 原生页面导航 | `voice.getStatus/update/test`，建议 `voice.read/write`。驱动安装和设备控制保留原生确认，隐藏密钥。先核实平台 supported |
| moments 朋友圈 | `/api/moments/settings`、`publish-settings`、`latest`、`read/result`、`action`、`publish-test/folder`、comments 管理 | 原生页面导航 | `moments.getSettings/update/read/publish`。建议分读取与发布权限。发布、评论、点赞涉及外部写入，需原生确认及明确目标 |
| reminders 提醒 | `api.reminders()`、`savePatch()`、`/api/reminders/cancel`、`/api/diary`、`/api/diary/generate`、联系人选择 | `reminders.list/create/cancel` 已实现，需 `reminders.read/write`，创建/取消逐次原生确认；主动与提醒的原生设置表单已接宿主草稿 | 提醒规则编辑、联系人选取与日记仍通过原生页；不复用原始 config |
| bridge 微信桥接 | `snapshot`，配置读取与 `savePatch()`，账号扫描、桥接及微信进程相关控制由宿主执行 | `runtime.getStatus()` 仅投影 bridgeConnected/wechatConnected | `bridge.getStatus/restart`，建议 `bridge.read/control`。账号和窗口标题不随状态返回，危险操作保留原生确认 |
| diagnostics 诊断 | `refreshStatus()`、`GET /api/status`、日志、`clearLogs()`、停内核后执行维护与重启 | `diagnostics.summary` 需 `diagnostics.read`，仅固定状态、计数和有限桥接状态 | 日志、导出、清理和维护仍走原生授权，不向主题暴露正文 |
| plugins 插件与主题 | `PluginMarketService` 目录、安装、启停、卸载，`applyThemePackage/clearThemePackage`，`api.patchConfig` 总开关 | 通过“插件市场”原生页管理市场，通过独立“外观与主题”页管理主题；`plugins.list` 需 `plugins.read`，只读 id/name/version/kind/enabled | 安装、启用执行代码、卸载和权限变更仍保留原生流程，尚未开放管理写接口 |
| settings 设置 | `api.settings/config/saveSettings/patchConfig`、模型测试、视觉测试、密钥清理、配置重置、`updateConfig()` | 有限宿主共用外观 settings.get/update，分别需 `settings.read/write`，每次写入原生确认；设置页外观草稿由宿主在页面重建间保留 | 主题管理页已支持布尔和数值偏好的编辑与隔离保存，保存后通过 `storage.changed` 通知活动主题。其他业务设置仍未开放。按字段分批制定接口，禁止通用 config 透传 |

## 跨页面能力

| 能力 | 当前接口 | 权限及约束 |
|---|---|---|
| 应用和平台信息 | `app.getInfo`、`whale.ready` | 基础读取，只包含 version/sdkVersion/platform |
| 候选主题首屏确认 | `theme.ready` | 确认当前文档首屏初始化完成，不替代宿主通信就绪 |
| 状态订阅 | `events.on/off` 支持 `runtime.changed`、`settings.changed`、`storage.changed`、`navigation.changed` | 固定快照或变更元数据，按主题权限过滤，退出或失败后解除订阅 |
| 宿主页面导航 | `navigation.getCurrent/navigate/openNative` | 返回或订阅 `{page}`；主题切页保持 HTML，原生导航明确覆盖目标页，不包含浏览历史 |
| 独立偏好 | `storage.get/set/remove/clear` | `storage`，当前主题 ID 隔离，64 KiB，不是配置写接口 |
| 窗口控制 | `window.minimize/maximize/restore` | `window`，仅活动主题，复用宿主窗口管理 |
| 能力查询 | `capabilities.get` | 根据声明、已实现接口和平台宿主决定控件可用性 |

## 状态与写入边界

内核进程和微信桥接由宿主控制器持有，主题不得把业务生命周期放进 HTML 卸载回调。页面销毁也不能主动停止它们。设置草稿管理器已接入 SettingsPage 外观字段、RemindersPage 的主动/提醒/日记设置、PersonaPage 编辑、BridgePage 兼容表单和 VoicePage 主要设置。页面销毁重建、列表刷新保留脏输入，保存过程中新增输入不会被旧请求覆盖；朋友圈发布和主动评论设置也已迁移；账号绑定评论助手、自动点赞/读取策略、手动交互输入及其余设置子模块仍需迁移。语音待保存密钥仅存于宿主内存，切换服务商清理跨服务商输入，成功保存后清除。人设预设切换与旧表单写入由宿主协调，不能把上一份草稿覆盖到新预设。草稿只跨页面重建保留，不跨进程重启。主题切换和 SDK 设置写入仍通过宿主保存保护流程处理未保存编辑。

SDK 扩展应复用既有 `LauncherApi`、服务和平台能力，继续使用现有 IPC、CSRF、Origin 和 token 检查。表中的既有 API 路径是维护者定位依据，主题不应自行 fetch 这些路径。权限名称标为建议时，需要先加入正式 schema 校验、bridge 和测试，再写入公开类型声明。

当前映射完成了十个业务页面的主要操作盘点；设置子模块及辅助页面仍需逐项细化。完整业务状态迁移、全部 HTML 页面实现及真实微信连接保持仍需单独验收，不能将原生导航等同于业务 SDK 完整覆盖。
