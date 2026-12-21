# WPF → Flutter 启动器行为对照

本轮基线：工作分支 `codex/html-theme-runtime`，已有主人搜索修复 `15f76ddc`；远端 main 为 `f7ba97c8`。工作区存在其他主题与设置改动，本记录仅反映检查时的源码与列出的回归，不代表已安装 EXE。未发送微信消息、未调用付费语音或实际发表朋友圈。

## 已确认与修复

| 操作链 | WPF 证据 | Flutter 证据 | 结论 |
| --- | --- | --- | --- |
| 主人输入搜索与选择 | `launcher/Views/PersonaPage.xaml.cs` 的 `SearchMasterAsync` | `persona_page.dart`、`contact_picker.dart` | 前一提交修复输入不刷新、微信号字段及重复账号过滤；页面内搜索改成弹窗属于交互差异 |
| 群聊选择：原群不在联系人缓存中 | `ContactCheckList.ReloadAsync` 为已选缺失 ID 补行 | `contact_picker.dart` 原先仅从 contacts 返回 selectedIds 的交集；`reminders_page.dart` 用结果整体替换配置 | 本轮修复：补行显示原 ID，默认保留并允许主动取消。两条新增测试修复前失败、修复后通过 |

## 第二轮确认并修复的差异

| 操作链 | WPF 行为与证据 | Flutter 当前行为与证据 | 影响 |
| --- | --- | --- | --- |
| 普通语音厂商音色搜索 | `VoiceSendPage.cs` 的 `search.TextChanged` 调用 `BindChoices`，按名称/ID 过滤并保留当前音色 | `voice_page.dart` 搜索输入仅进入草稿；`_choices` 不读取搜索值；需重新点击查询才能将 search 发给 host | 已修复：本地按名称和 ID 即时筛选，保留当前选择；不增加查询请求，清空搜索恢复全部候选 |
| 黑白名单中缓存缺失的已选联系人 | `ContactCheckList.ReloadAsync` 显示缺失 ID 供取消 | `bridge_page.dart` 的 `_ContactsDialog` 保留 `_selected`，但只渲染 `widget.contacts` | 已修复：补行显示原 ID；白名单和黑名单分别验证取消并保存其他成员 |
| 日记补写与重试说明 | `ReminderPage.xaml` 显示错过补写、失败每 5 分钟重试最多 3 次 | `reminders_page.dart` 只提示每天最多一篇、仅主人私聊、当天已有跳过 | 已补齐补写和重试说明；未修改调度器 |

## 已检查但不能据此认定全部一致

- 桥接账号卡区分配置已选与心跳确认，具备切换锁定；未操作真实账号切换。
- 提醒设置的 groupIdle 字段回填、保存键及列表状态：已有页面测试通过。多选回归原来将缓存缺失的旧 ID 丢失当成预期，本轮改为保留旧 ID。
- 朋友圈自动发表、自动评论与读取/互动都有对应 API 调用；页面测试覆盖自动策略回填、评论配置保存和预览。运行中的桥接发送确认不在本轮证据中。
- 诊断页存在自检、UIA、导出、原文开关、日志筛选和记忆备份恢复入口；仅核对入口，未做破坏性恢复与重置。
- 主题、插件、表情、设置页面存在并行未提交改动，本轮不覆盖修改。未完成逐字段、失败回滚、迟到请求和页面离开保存的全面核对。

## 验证范围

- `flutter test test/contact_picker_test.dart test/persona_page_test.dart test/reminders_page_test.dart test/voice_page_test.dart test/moments_page_test.dart`：11 项通过。
- 本轮共用选择器与测试文件静态分析通过。
- 先前全仓静态分析发现 `launcher_regressions_test.dart` 的 restartBridge 覆盖签名不匹配及其他主题检查问题；本轮不把局部通过写成全仓通过。
- 启动器待构建，未做真实客户端安装验收。


## 第二轮新增断点

- 黑名单全部静音：WPF `ContactCheckList` 提供开关，保存 `group.mutedGroups: ["*"]`；Flutter 原先没有开关。现恢复开关、已有配置识别和名单禁用；窗口内开关来回切换保留原逐人名单。回归验证开启静音、取消已有静音、恢复窗口内名单。与 WPF 一致，保存 `['*']` 后不会额外持久化以前的逐人名单。
- 指定对话清空记忆：WPF 绑定 `MemoryChatItem.Key`；Flutter 原先按 label/title 定位第一条，实际接口返回 title，不保证唯一。现选择值绑定会话 key，名称附带 key，并直接提交该 key。回归构造两个相同显示名称，选择第二条并断言 reset 请求为第二条 key。修复前无法按 key 区分，修复后通过；仅 mock 接口，未清空真实记忆。

## 第二轮扩展核对

- 提醒数字字段：Flutter 本地仅校验非负整数，WPF 输入控件提供范围。核对 `src/infra/configSchema.js` 后确认服务端仍限制范围，不能认定为可绕过限制；部分范围本就与旧 WPF 不一致（例如 care.quietAfterMinutes 的服务端上限 1440，WPF 为 240），因此未机械复制旧上限。这是输入提示与前置校验的剩余差异。
- 语音测试：`_action('test')` 先显示真实发送确认，等待 `_save()`；保存失败会抛出并阻断 test 调用。未实际发送语音。
- 表情页：核对 WPF 分类添加/删除、图片上传、测试发送、目录入口与收集开关对应 Flutter 操作。Flutter 有对应处理函数；本轮不覆盖该页正在进行的并行修改，入口存在不等于实际发送通过。
- 插件市场：核对 WPF 搜索、分类、已安装、刷新与本地安装入口，Flutter 仍有对应业务；本轮未安装/卸载真实插件，未将对应入口存在记为完整验收。
- 人设预设选择、指定记忆清空、人设保存与主人绑定的页面回归通过。未执行真实数据导入导出或删除。

## 第二轮验证

- 15 个相关测试文件共 44 项通过：联系人、人设、迁移交互、语音及草稿、提醒及草稿、桥接/人设草稿、人设预设及市场、朋友圈、设置 schema/行为、插件设置表单/校验。
- 本轮涉及的 6 个 Dart 源码/测试文件静态分析无问题。
- 全仓 `flutter analyze` 仍报 4 项既有问题：`launcher_regressions_test.dart` 的 restartBridge 覆盖签名错误、主题服务单行 if、并行主题验收测试的 List 类型推断及未使用变量。未修改这些非本轮文件，未声明全仓绿灯。
- 本轮修改完成后分层、发布自检和隐私扫描通过。完整安装构建及 Windows 真实客户端验收仍待完成。


## 合并分支重新验证

前述 44 项定向回归与全仓分析错误描述属于原主题开发工作区，不是本次合并分支的结果。

本次从 `origin/main` 的 `f7ba97c8` 单独建立 `codex/launcher-migration-fixes`，仅移入本记录涉及的联系人、人设记忆、黑白名单、音色搜索与日记文案修复，未移入主题功能或其他任务的未提交修改。冲突仅适配 main 的语音页面状态更新方式及合并测试；更新记录加入 main 当前开发版 4.8.0。

- Flutter 全项目静态分析通过。
- Flutter 全量测试 343 项通过、5 项跳过。
- 分层检查、发布自检与隐私扫描通过。
- 未执行真实微信消息发送、记忆清空、客户端安装或实际语音合成；启动器待构建。
