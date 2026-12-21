# WPF → Flutter 启动器行为对照

本轮基线：工作分支 `codex/html-theme-runtime`，已有主人搜索修复 `15f76ddc`；远端 main 为 `f7ba97c8`。工作区存在其他主题与设置改动，本记录仅反映检查时的源码与列出的回归，不代表已安装 EXE。未发送微信消息、未调用付费语音或实际发表朋友圈。

## 已确认与修复

| 操作链 | WPF 证据 | Flutter 证据 | 结论 |
| --- | --- | --- | --- |
| 主人输入搜索与选择 | `launcher/Views/PersonaPage.xaml.cs` 的 `SearchMasterAsync` | `persona_page.dart`、`contact_picker.dart` | 前一提交修复输入不刷新、微信号字段及重复账号过滤；页面内搜索改成弹窗属于交互差异 |
| 群聊选择：原群不在联系人缓存中 | `ContactCheckList.ReloadAsync` 为已选缺失 ID 补行 | `contact_picker.dart` 原先仅从 contacts 返回 selectedIds 的交集；`reminders_page.dart` 用结果整体替换配置 | 本轮修复：补行显示原 ID，默认保留并允许主动取消。两条新增测试修复前失败、修复后通过 |

## 确认的待修差异

| 操作链 | WPF 行为与证据 | Flutter 当前行为与证据 | 影响 |
| --- | --- | --- | --- |
| 普通语音厂商音色搜索 | `VoiceSendPage.cs` 的 `search.TextChanged` 调用 `BindChoices`，按名称/ID 过滤并保留当前音色 | `voice_page.dart` 搜索输入仅进入草稿；`_choices` 不读取搜索值；需重新点击查询才能将 search 发给 host | 已加载列表不随输入过滤；尚未完成本地过滤的修复与回归 |
| 黑白名单中缓存缺失的已选联系人 | `ContactCheckList.ReloadAsync` 显示缺失 ID 供取消 | `bridge_page.dart` 的 `_ContactsDialog` 保留 `_selected`，但只渲染 `widget.contacts` | 保存不会丢失这些 ID，但用户无法在列表中看到或取消；与共用选择器是两个独立实现，尚未修复 |
| 日记补写与重试说明 | `ReminderPage.xaml` 显示错过补写、失败每 5 分钟重试最多 3 次 | `reminders_page.dart` 只提示每天最多一篇、仅主人私聊、当天已有跳过 | 帮助信息遗漏；不能从文案差异推断调度器功能缺失 |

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
