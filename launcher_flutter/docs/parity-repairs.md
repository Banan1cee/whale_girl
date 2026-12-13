# WPF 差距追平记录

本记录按 WPF 源码与 Flutter 当前实现核对。`control-audit.json` 继续保留为控件来源清单；
只有对应实现和自动测试都存在时才在这里记录为已追平。

## 公共框架

| 差距 | 修复 | 可复验测试 |
|---|---|---|
| 页头按钮窄屏消失或右边缘不固定 | 标题与主要操作同排，次要操作进入右侧更多菜单 | `shared_controls_test.dart` |
| 自动保存失败时页面被错误提示撑出屏幕 | 有界高度时让页面滚动区占剩余空间，提示固定在底部 | `moments_page_test.dart`；`launcher_regressions_test.dart` |
| 弹窗透明、长文遮住操作按钮 | 不透明表面、正文独立滚动、底部操作固定 | `dialog_regressions_test.dart` |
| 启动/停止与轮询共用忙碌状态 | 轮询失败不再长期锁住按钮 | `launcher_regressions_test.dart` |

## 状态页

| 差距 | 修复 | 可复验测试 |
|---|---|---|
| 主机保活、自启、远程进程、屏幕控制缺少真实平台调用 | Windows 走原生 MethodChannel，配置原子落盘 | `host_control_test.dart` |
| 关闭屏幕和唤醒可绕过远程授权 | 平台操作读取 `displayControl`，未授权时拒绝 | `host_control_test.dart` |

## 人设页

| 差距 | 修复 | 可复验测试 |
|---|---|---|
| 缺少“她怎么叫你” | 恢复 `ownerName`，同时保存 `/api/settings` 的 `userName` | `persona_page_test.dart` |
| 缺少别名/外号 | 恢复一行一个别名，写入 `persona.aliases` | `persona_page_test.dart` |
| 缺少多主人账号管理 | 恢复昵称与内部 ID 成对添加、编辑、删除，并同步三项 `persona.master.*` 配置 | `persona_page_test.dart` |
| 缺少私聊/群聊历史条数 | 恢复 4–400 / 2–300 范围 | `persona_page_test.dart` |
| 缺少字数上限、气泡数、颜文字概率 | 恢复 WPF 字段和接口值 | `persona_page_test.dart` |
| 缺清空指定对话记忆 | 恢复 `/api/memory/chats` 与 `/api/memory/chats/reset` 流程和危险确认 | `persona_page_test.dart` |

## 朋友圈页

| 差距 | 修复 | 可复验测试 |
|---|---|---|
| 缺自动点赞开关 | 读取并保存 `moments.autoLike` | `moments_page_test.dart` |
| 缺自动读取周期 | 读取并保存 `moments.autoReadEveryHours` | `moments_page_test.dart` |
| 缺最近缓存自动恢复 | 读取 `/api/moments/latest` | `moments_page_test.dart` |
| 缺手动点赞/取消点赞/评论/回复 | 恢复动作选择、任务轮询和未确认提示 | `moments_page_test.dart` |
| 缺复制文案 | 恢复剪贴板操作 | `moments_page_test.dart` |

## 主动与提醒页

| 差距 | 修复 | 可复验测试 |
|---|---|---|
| 只显示通用自动保存，缺 WPF 显式保存按钮 | 恢复保存日记、规则、主动搭话、群聊开话题按钮 | `reminders_page_test.dart` |
| 主动搭话标签与 WPF 不一致 | 恢复“开启定时关心 / 只找主人 / 允许定时关心群聊 / 允许主动找别人” | `reminders_page_test.dart` |
| 缺群聊冷场开话题 | 恢复开关、安静时长、间隔、每日上限、时段和群 ID | `reminders_page_test.dart` |

## 设置页

| 差距 | 修复 | 可复验测试 |
|---|---|---|
| 程序加载触发误保存 | 加载期不进入自动保存修订 | `settings_behavior_test.dart` |
| 服务商切换未同步地址、模型和识图回退 | 按 `/api/settings` 契约同步并保存 | `settings_behavior_test.dart` |
| 密钥空值误清除 | 空值保留，显式清除走清除接口 | `settings_behavior_test.dart`；`test-local-configuration.cjs` |
| 列表字段被当成字符串 | 多行文本与数组双向转换 | `settings_behavior_test.dart` |
| 内核未启动时旧记忆无法转换 | 调用原版 `scripts/migrate-memory.js --auto-upgrade` | `legacy_memory_import_test.dart` |

## 主题与插件设置

| 差距 | 修复 | 可复验测试 |
|---|---|---|
| 插件字段颜色没有调色窗 | 恢复 RGB 三滑轨、取消不写回、确认归一化 | `plugin_settings_form_test.dart` |
| 主题保存不核对归属 | 保存和重启恢复都校验 `pluginId == theme.id` | `launcher_theme_package_test.dart` |
| 只校验主题自身颜色，漏最终弹窗配色 | 在明暗最终调色板下验证弹窗正文对比度 | `launcher_theme_package_test.dart` |
| 10 页主题 token 覆盖无证据 | 使用差异主题渲染十页，并检查侧栏选中色 | `theme_token_coverage_test.dart` |
| 缺少 1 级可执行主题 | 支持包内背景、声明式 Widget、Dart、HTML 和脚本 | `launcher_theme_surface_test.dart`；`plugin_market_service_test.dart` |

## 未替代的验收

自动测试覆盖的是实现契约、布局无异常和资源生命周期。WPF 并排视觉截图、真实微信发送、
Linux/macOS 原生 WebView 和语音设备仍需在对应系统上用受控目标实测，不能由 Windows
单元测试代替。
