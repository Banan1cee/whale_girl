# WPF → Flutter 控件核对清单

本清单从 XAML、运行时 C# 和设置字段导出结构提取。全部初始标为待验收；同名控件不代表行为相同。完整事件证据、条件、接口和范围见 `control-audit.json`。

| 页面 | 控件数 |
|---|---:|
| status | 10 |
| persona | 29 |
| stickers | 17 |
| voice | 22 |
| moments | 25 |
| reminders | 18 |
| bridge | 26 |
| diagnostics | 17 |
| plugins | 20 |
| settings | 124 |

| 页面 | 类型 | 控件 / 字段 | 原版入口 | 状态 |
|---|---|---|---|---|
| status | Button | ⟳ 刷新 | launcher/Views/StatusPage.xaml | 待逐项行为验收 |
| status | Expander | 用量与主动搭话 | launcher/Views/StatusPage.xaml | 待逐项行为验收 |
| status | Expander | 主机与远程控制 | launcher/Views/StatusPage.xaml | 待逐项行为验收 |
| status | ComboBox | HostKeepAwake | launcher/Views/StatusPage.xaml | 待逐项行为验收 |
| status | Button | 关闭屏幕 | launcher/Views/StatusPage.xaml | 待逐项行为验收 |
| status | CheckBox | 允许手机启动内核 | launcher/Views/StatusPage.xaml | 待逐项行为验收 |
| status | CheckBox | 开机自启 | launcher/Views/StatusPage.xaml | 待逐项行为验收 |
| status | CheckBox | 允许远程开关屏幕 | launcher/Views/StatusPage.xaml | 待逐项行为验收 |
| status | Button | ? | launcher/Views/StatusPage.xaml | 待逐项行为验收 |
| status | ListBox | Recent | launcher/Views/StatusPage.xaml | 待逐项行为验收 |
| persona | Button | 重新读取 | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | Button | 点击编辑人设名称 | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | ComboBox | CmbPreset | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | Button | 应用选中预设 | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | Button | 创建自定义人设 | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | Button | 打包分享 | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | Button | 仅分享提示词 | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | Button | 更新此预设 | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | Button | 恢复作者版本 | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | Button | 重命名 | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | Button | 删除预设 | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | TextBox | TxtName | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | TextBox | TxtJob | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | TextBox | TxtPerson | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | Expander | 外观与经历 | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | TextBox | TxtLook | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | TextBox | TxtBack | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | Expander | 自定义补充提示词 | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | TextBox | TxtPrompt | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | TextBox | TxtOwner | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | TextBox | TxtMasterSearch | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | ListBox | MasterSuggest | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | TextBox | TxtAliases | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | Slider | SldEmoji | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | Expander | 清空指定对话记忆 | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | ComboBox | CmbMemoryChat | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | Button | 刷新对话列表 | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | Button | 清空该对话记忆 | launcher/Views/PersonaPage.xaml | 待逐项行为验收 |
| persona | runtime-C# | ·  | launcher/Views/PersonaPage.xaml.cs:288 | 待逐项行为验收 |
| stickers | Button | 打开总目录 | launcher/Views/StickerPage.xaml | 待逐项行为验收 |
| stickers | Button | ⟳ 刷新 | launcher/Views/StickerPage.xaml | 待逐项行为验收 |
| stickers | CheckBox | 启用表情包 | launcher/Views/StickerPage.xaml | 待逐项行为验收 |
| stickers | TextBox | TxtDir | launcher/Views/StickerPage.xaml | 待逐项行为验收 |
| stickers | TextBox | TxtTestChat | launcher/Views/StickerPage.xaml | 待逐项行为验收 |
| stickers | Button | 排队测试发送 | launcher/Views/StickerPage.xaml | 待逐项行为验收 |
| stickers | Slider | SldDemand | launcher/Views/StickerPage.xaml | 待逐项行为验收 |
| stickers | CheckBox | 没写标记也补一张（必发） | launcher/Views/StickerPage.xaml | 待逐项行为验收 |
| stickers | Button | 保存频率 | launcher/Views/StickerPage.xaml | 待逐项行为验收 |
| stickers | CheckBox | 自动收集收到的表情包 | launcher/Views/StickerPage.xaml | 待逐项行为验收 |
| stickers | Button | 打开收集文件夹 | launcher/Views/StickerPage.xaml | 待逐项行为验收 |
| stickers | TextBox | TxtNewCat | launcher/Views/StickerPage.xaml | 待逐项行为验收 |
| stickers | Button | ＋ 新分类 | launcher/Views/StickerPage.xaml | 待逐项行为验收 |
| stickers | Button | 删除分类 | launcher/Views/StickerPage.xaml | 待逐项行为验收 |
| stickers | Button | 上传图片… | launcher/Views/StickerPage.xaml | 待逐项行为验收 |
| stickers | Button | 导入预设表情包 | launcher/Views/StickerPage.xaml | 待逐项行为验收 |
| stickers | Button | 打开本分类文件夹 | launcher/Views/StickerPage.xaml | 待逐项行为验收 |
| voice | runtime-C# | 回复方式 | launcher/Views/VoiceSendPage.cs:111 | 待逐项行为验收 |
| voice | runtime-C# | 随机概率（0～100%） | launcher/Views/VoiceSendPage.cs:116 | 待逐项行为验收 |
| voice | runtime-C# | 微信录音快捷键 | launcher/Views/VoiceSendPage.cs:119 | 待逐项行为验收 |
| voice | runtime-C# | 语音合成最长等待（5～90 秒，推荐 20 秒） | launcher/Views/VoiceSendPage.cs:121 | 待逐项行为验收 |
| voice | runtime-C# | 模型与音色 | launcher/Views/VoiceSendPage.cs:127 | 待逐项行为验收 |
| voice | runtime-C# | 语音厂商 | launcher/Views/VoiceSendPage.cs:129 | 待逐项行为验收 |
| voice | runtime-C# | 打开当前厂商的 Key 页面 | launcher/Views/VoiceSendPage.cs:131 | 待逐项行为验收 |
| voice | runtime-C# | 当前厂商 API Key（留空沿用该厂商已保存的 Key） | launcher/Views/VoiceSendPage.cs:134 | 待逐项行为验收 |
| voice | runtime-C# | 测试 API Key 连接 | launcher/Views/VoiceSendPage.cs:136 | 待逐项行为验收 |
| voice | runtime-C# | 语音模型 | launcher/Views/VoiceSendPage.cs:146 | 待逐项行为验收 |
| voice | runtime-C# | 回复音色 | launcher/Views/VoiceSendPage.cs:147 | 待逐项行为验收 |
| voice | runtime-C# | 语气指令（可选） | launcher/Views/VoiceSendPage.cs:149 | 待逐项行为验收 |
| voice | runtime-C# | 搜索其他音色（可选） | launcher/Views/VoiceSendPage.cs:153 | 待逐项行为验收 |
| voice | runtime-C# | 读取模型和音色 | launcher/Views/VoiceSendPage.cs:154 | 待逐项行为验收 |
| voice | runtime-C# | 高级：手动填写模型 / 音色 ID | launcher/Views/VoiceSendPage.cs:175 | 待逐项行为验收 |
| voice | runtime-C# | 声卡与测试 | launcher/Views/VoiceSendPage.cs:178 | 待逐项行为验收 |
| voice | runtime-C# | 虚拟声卡播放端（例如 CABLE Input） | launcher/Views/VoiceSendPage.cs:182 | 待逐项行为验收 |
| voice | runtime-C# | 刷新声卡 | launcher/Views/VoiceSendPage.cs:183 | 待逐项行为验收 |
| voice | runtime-C# | 保存语音配置 | launcher/Views/VoiceSendPage.cs:187 | 待逐项行为验收 |
| voice | runtime-C# | 发送测试语音到文件传输助手 | launcher/Views/VoiceSendPage.cs:189 | 待逐项行为验收 |
| voice | runtime-C# | 虚拟声卡驱动 | launcher/Views/VoiceSendPage.cs:205 | 待逐项行为验收 |
| voice | runtime-C# | 安装 VB-CABLE 官方驱动 | launcher/Views/VoiceSendPage.cs:206 | 待逐项行为验收 |
| moments | CheckBox | 启用朋友圈发表（强制前台） | launcher/Views/MomentsPage.xaml | 待逐项行为验收 |
| moments | CheckBox | 定时自动发表 | launcher/Views/MomentsPage.xaml | 待逐项行为验收 |
| moments | CheckBox | 按情绪配一张图片 | launcher/Views/MomentsPage.xaml | 待逐项行为验收 |
| moments | TextBox | 6 | launcher/Views/MomentsPage.xaml | 待逐项行为验收 |
| moments | TextBox | 1 | launcher/Views/MomentsPage.xaml | 待逐项行为验收 |
| moments | Button | 保存自动发表设置 | launcher/Views/MomentsPage.xaml | 待逐项行为验收 |
| moments | Button | 立即发表一条 | launcher/Views/MomentsPage.xaml | 待逐项行为验收 |
| moments | Button | 刷新状态 | launcher/Views/MomentsPage.xaml | 待逐项行为验收 |
| moments | Button | 开心图片目录 | launcher/Views/MomentsPage.xaml | 待逐项行为验收 |
| moments | Button | 傲娇图片目录 | launcher/Views/MomentsPage.xaml | 待逐项行为验收 |
| moments | Button | 炸毛图片目录 | launcher/Views/MomentsPage.xaml | 待逐项行为验收 |
| moments | CheckBox | 只看自己 | launcher/Views/MomentsPage.xaml | 待逐项行为验收 |
| moments | TextBox | TxtKeyword | launcher/Views/MomentsPage.xaml | 待逐项行为验收 |
| moments | TextBox | TxtUsername | launcher/Views/MomentsPage.xaml | 待逐项行为验收 |
| moments | Button | 读取最近 20 条 | launcher/Views/MomentsPage.xaml | 待逐项行为验收 |
| moments | CheckBox | 自动点赞（模型判断） | launcher/Views/MomentsPage.xaml | 待逐项行为验收 |
| moments | ComboBox | CmbAutoRead | launcher/Views/MomentsPage.xaml | 待逐项行为验收 |
| moments | Expander | 手动互动 | launcher/Views/MomentsPage.xaml | 待逐项行为验收 |
| moments | TextBox | TxtPublisher | launcher/Views/MomentsPage.xaml | 待逐项行为验收 |
| moments | ComboBox | ActionBox | launcher/Views/MomentsPage.xaml | 待逐项行为验收 |
| moments | TextBox | TxtComment | launcher/Views/MomentsPage.xaml | 待逐项行为验收 |
| moments | TextBox | TxtReplyTo | launcher/Views/MomentsPage.xaml | 待逐项行为验收 |
| moments | Button | 执行所选互动 | launcher/Views/MomentsPage.xaml | 待逐项行为验收 |
| moments | Button | 复制文案 | launcher/Views/MomentsPage.xaml | 待逐项行为验收 |
| moments | TextBox | TxtOutput | launcher/Views/MomentsPage.xaml | 待逐项行为验收 |
| reminders | Button | ⟳ 刷新 | launcher/Views/ReminderPage.xaml | 待逐项行为验收 |
| reminders | CheckBox | 每天自动写 | launcher/Views/ReminderPage.xaml | 待逐项行为验收 |
| reminders | CheckBox | 写完发给主人 | launcher/Views/ReminderPage.xaml | 待逐项行为验收 |
| reminders | Button | 保存日记设置 | launcher/Views/ReminderPage.xaml | 待逐项行为验收 |
| reminders | Button | 立即写一篇 | launcher/Views/ReminderPage.xaml | 待逐项行为验收 |
| reminders | Button | 打开文件夹 | launcher/Views/ReminderPage.xaml | 待逐项行为验收 |
| reminders | CheckBox | 开启提醒 | launcher/Views/ReminderPage.xaml | 待逐项行为验收 |
| reminders | Button | 保存规则 | launcher/Views/ReminderPage.xaml | 待逐项行为验收 |
| reminders | Button | 黑白名单 | launcher/Views/ReminderPage.xaml | 待逐项行为验收 |
| reminders | CheckBox | 开启定时关心 | launcher/Views/ReminderPage.xaml | 待逐项行为验收 |
| reminders | CheckBox | 只找主人 | launcher/Views/ReminderPage.xaml | 待逐项行为验收 |
| reminders | CheckBox | 允许定时关心群聊 | launcher/Views/ReminderPage.xaml | 待逐项行为验收 |
| reminders | CheckBox | 允许主动找别人 | launcher/Views/ReminderPage.xaml | 待逐项行为验收 |
| reminders | Button | 保存主动搭话 | launcher/Views/ReminderPage.xaml | 待逐项行为验收 |
| reminders | CheckBox | 开启群聊冷场开话题 | launcher/Views/ReminderPage.xaml | 待逐项行为验收 |
| reminders | Button | 保存群聊开话题 | launcher/Views/ReminderPage.xaml | 待逐项行为验收 |
| reminders | Expander | 有人说话时，允许在哪些群偶尔插话 | launcher/Views/ReminderPage.xaml | 待逐项行为验收 |
| reminders | Button | 删除 | launcher/Views/ReminderPage.xaml | 待逐项行为验收 |
| bridge | Button | 发言范围 · 黑白名单 | launcher/Views/BridgePage.xaml | 待逐项行为验收 |
| bridge | Button | ⟳ 刷新账号 | launcher/Views/BridgePage.xaml | 待逐项行为验收 |
| bridge | Button | ⟳ 重启桥接 | launcher/Views/BridgePage.xaml | 待逐项行为验收 |
| bridge | Button |  | launcher/Views/BridgePage.xaml | 待逐项行为验收 |
| bridge | ComboBox | CmbSend | launcher/Views/BridgePage.xaml | 待逐项行为验收 |
| bridge | Expander | 账号与图片兼容 | launcher/Views/BridgePage.xaml | 待逐项行为验收 |
| bridge | CheckBox | 双开守卫 | launcher/Views/BridgePage.xaml | 待逐项行为验收 |
| bridge | TextBox | TxtAccount | launcher/Views/BridgePage.xaml | 待逐项行为验收 |
| bridge | ComboBox | CmbImageFetch | launcher/Views/BridgePage.xaml | 待逐项行为验收 |
| bridge | CheckBox | 启用拍一拍 | launcher/Views/BridgePage.xaml | 待逐项行为验收 |
| bridge | Expander | 后台发送兼容 | launcher/Views/BridgePage.xaml | 待逐项行为验收 |
| bridge | ComboBox | CmbCharMode | launcher/Views/BridgePage.xaml | 待逐项行为验收 |
| bridge | CheckBox | 微信最小化时允许恢复窗口 | launcher/Views/BridgePage.xaml | 待逐项行为验收 |
| bridge | CheckBox | 发送后回读确认 | launcher/Views/BridgePage.xaml | 待逐项行为验收 |
| bridge | CheckBox | 跳过 GBK 编不了的字符 | launcher/Views/BridgePage.xaml | 待逐项行为验收 |
| bridge | CheckBox | 跟随 | launcher/Views/BridgePage.xaml | 待逐项行为验收 |
| bridge | CheckBox | 仅错误 | launcher/Views/BridgePage.xaml | 待逐项行为验收 |
| bridge | TextBox | TxtSearch | launcher/Views/BridgePage.xaml | 待逐项行为验收 |
| bridge | Button | 暂停 | launcher/Views/BridgePage.xaml | 待逐项行为验收 |
| bridge | Button | 清屏 | launcher/Views/BridgePage.xaml | 待逐项行为验收 |
| bridge | Button | 复制 | launcher/Views/BridgePage.xaml | 待逐项行为验收 |
| bridge | ListBox | Console | launcher/Views/BridgePage.xaml | 待逐项行为验收 |
| bridge | Button | 打开日志文件 | launcher/Views/BridgePage.xaml | 待逐项行为验收 |
| bridge | runtime-C# | 自动：后台优先，失败回前台 | launcher/Views/BridgePage.xaml.cs:485 | 待逐项行为验收 |
| bridge | runtime-C# | 仅前台：剪贴板粘贴 | launcher/Views/BridgePage.xaml.cs:486 | 待逐项行为验收 |
| bridge | runtime-C# | 后台严格（原有设置） | launcher/Views/BridgePage.xaml.cs:488 | 待逐项行为验收 |
| diagnostics | Button | ⟳ 重新自检 | launcher/Views/DiagPage.xaml | 待逐项行为验收 |
| diagnostics | Button | UIA 自检 | launcher/Views/DiagPage.xaml | 待逐项行为验收 |
| diagnostics | Button | 数据目录 | launcher/Views/DiagPage.xaml | 待逐项行为验收 |
| diagnostics | CheckBox | 包含原文 | launcher/Views/DiagPage.xaml | 待逐项行为验收 |
| diagnostics | Button | 导出日志 | launcher/Views/DiagPage.xaml | 待逐项行为验收 |
| diagnostics | CheckBox | 仅异常 | launcher/Views/DiagPage.xaml | 待逐项行为验收 |
| diagnostics | TextBox | TxtSearch | launcher/Views/DiagPage.xaml | 待逐项行为验收 |
| diagnostics | ComboBox | CmbTail | launcher/Views/DiagPage.xaml | 待逐项行为验收 |
| diagnostics | Button | 清屏 | launcher/Views/DiagPage.xaml | 待逐项行为验收 |
| diagnostics | Button | 复制 | launcher/Views/DiagPage.xaml | 待逐项行为验收 |
| diagnostics | ListBox | Logs | launcher/Views/DiagPage.xaml | 待逐项行为验收 |
| diagnostics | Button | 备份记忆 | launcher/Views/DiagPage.xaml | 待逐项行为验收 |
| diagnostics | Button | 恢复记忆 | launcher/Views/DiagPage.xaml | 待逐项行为验收 |
| diagnostics | Button | 重置全部 | launcher/Views/DiagPage.xaml | 待逐项行为验收 |
| diagnostics | runtime-C# | runtime\\node.exe | launcher/Views/DiagPage.xaml.cs:167 | 待逐项行为验收 |
| diagnostics | runtime-C# | runtime\\python\\python.exe | launcher/Views/DiagPage.xaml.cs:168 | 待逐项行为验收 |
| diagnostics | runtime-C# | node | launcher/Views/DiagPage.xaml.cs:1191 | 待逐项行为验收 |
| plugins | Button | 文档（必看） ▾ | launcher/Views/PluginMarketPage.xaml | 待逐项行为验收 |
| plugins | Button | 从本地安装… | launcher/Views/PluginMarketPage.xaml | 待逐项行为验收 |
| plugins | Button | 刷新 | launcher/Views/PluginMarketPage.xaml | 待逐项行为验收 |
| plugins | Button | 发现 | launcher/Views/PluginMarketPage.xaml | 待逐项行为验收 |
| plugins | Button | 已安装 | launcher/Views/PluginMarketPage.xaml | 待逐项行为验收 |
| plugins | Button | 启用插件、人设与主题 | launcher/Views/PluginMarketPage.xaml | 待逐项行为验收 |
| plugins | Button | 全部 | launcher/Views/PluginMarketPage.xaml | 待逐项行为验收 |
| plugins | Button | LV.0 | launcher/Views/PluginMarketPage.xaml | 待逐项行为验收 |
| plugins | Button | LV.1 | launcher/Views/PluginMarketPage.xaml | 待逐项行为验收 |
| plugins | Button | LV.2 | launcher/Views/PluginMarketPage.xaml | 待逐项行为验收 |
| plugins | Button | LV.3 | launcher/Views/PluginMarketPage.xaml | 待逐项行为验收 |
| plugins | Button | LV.4 | launcher/Views/PluginMarketPage.xaml | 待逐项行为验收 |
| plugins | TextBox | Search | launcher/Views/PluginMarketPage.xaml | 待逐项行为验收 |
| plugins | Button | × | launcher/Views/PluginMarketPage.xaml | 待逐项行为验收 |
| plugins | Button | ← 返回插件市场 | launcher/Views/PluginMarketPage.xaml | 待逐项行为验收 |
| plugins | Button | 下载与安装指南 | launcher/Views/PluginMarketPage.xaml | 待逐项行为验收 |
| plugins | Button | 免责声明 | launcher/Views/PluginMarketPage.xaml | 待逐项行为验收 |
| plugins | Button | 下载插件作者 Skill | launcher/Views/PluginMarketPage.xaml | 待逐项行为验收 |
| plugins | Button | 插件市场规范 | launcher/Views/PluginMarketPage.xaml | 待逐项行为验收 |
| plugins | Button | 安全检测与溯源 | launcher/Views/PluginMarketPage.xaml | 待逐项行为验收 |
| settings | runtime-C# | 管理员魔咒 | launcher/Views/SettingsPage.xaml.cs:205 | 待逐项行为验收 |
| settings | runtime-C# | 管理员口令 | launcher/Views/SettingsPage.xaml.cs:209 | 待逐项行为验收 |
| settings | runtime-C# | 高级模式 | launcher/Views/SettingsPage.xaml.cs:244 | 待逐项行为验收 |
| settings | runtime-C# | 群聊回复方式 | launcher/Views/SettingsPage.xaml.cs:369 | 待逐项行为验收 |
| settings | runtime-C# | 外观 | launcher/Views/SettingsPage.xaml.cs:376 | 待逐项行为验收 |
| settings | runtime-C# | 主题 | launcher/Views/SettingsPage.xaml.cs:386 | 待逐项行为验收 |
| settings | runtime-C# | 背景图片 | launcher/Views/SettingsPage.xaml.cs:439 | 待逐项行为验收 |
| settings | runtime-C# | 等比裁剪（铺满） | launcher/Views/SettingsPage.xaml.cs:443 | 待逐项行为验收 |
| settings | runtime-C# | 拉伸铺满 | launcher/Views/SettingsPage.xaml.cs:444 | 待逐项行为验收 |
| settings | runtime-C# | 等比完整（留边） | launcher/Views/SettingsPage.xaml.cs:445 | 待逐项行为验收 |
| settings | runtime-C# | 背景填充 | launcher/Views/SettingsPage.xaml.cs:452 | 待逐项行为验收 |
| settings | runtime-C# | 背景模糊 | launcher/Views/SettingsPage.xaml.cs:474 | 待逐项行为验收 |
| settings | runtime-C# | 背景透明度 | launcher/Views/SettingsPage.xaml.cs:495 | 待逐项行为验收 |
| settings | runtime-C# | 面板不透明度 | launcher/Views/SettingsPage.xaml.cs:516 | 待逐项行为验收 |
| settings | runtime-C# | 莫奈取色 | launcher/Views/SettingsPage.xaml.cs:532 | 待逐项行为验收 |
| settings | runtime-C# | 主题色 | launcher/Views/SettingsPage.xaml.cs:535 | 待逐项行为验收 |
| settings | runtime-C# | accent | launcher/Views/SettingsPage.xaml.cs:535 | 待逐项行为验收 |
| settings | runtime-C# | 遮罩色 | launcher/Views/SettingsPage.xaml.cs:537 | 待逐项行为验收 |
| settings | runtime-C# | tint | launcher/Views/SettingsPage.xaml.cs:537 | 待逐项行为验收 |
| settings | runtime-C# | 文字色 | launcher/Views/SettingsPage.xaml.cs:539 | 待逐项行为验收 |
| settings | runtime-C# | text | launcher/Views/SettingsPage.xaml.cs:539 | 待逐项行为验收 |
| settings | runtime-C# | 文字描边 | launcher/Views/SettingsPage.xaml.cs:549 | 待逐项行为验收 |
| settings | runtime-C# | 配色重置 | launcher/Views/SettingsPage.xaml.cs:554 | 待逐项行为验收 |
| settings | runtime-C# | 当前主题 | launcher/Views/SettingsPage.xaml.cs:573 | 待逐项行为验收 |
| settings | runtime-C# | 字体  | launcher/Views/SettingsPage.xaml.cs:611 | 待逐项行为验收 |
| settings | runtime-C# | 字号  | launcher/Views/SettingsPage.xaml.cs:612 | 待逐项行为验收 |
| settings | runtime-C# | 圆角  | launcher/Views/SettingsPage.xaml.cs:613 | 待逐项行为验收 |
| settings | runtime-C# | 间距  | launcher/Views/SettingsPage.xaml.cs:614 | 待逐项行为验收 |
| settings | runtime-C# | 弹窗底色  | launcher/Views/SettingsPage.xaml.cs:615 | 待逐项行为验收 |
| settings | runtime-C# | 弹窗描边  | launcher/Views/SettingsPage.xaml.cs:616 | 待逐项行为验收 |
| settings | runtime-C# | 弹窗圆角  | launcher/Views/SettingsPage.xaml.cs:617 | 待逐项行为验收 |
| settings | runtime-C# | 页面样式 | launcher/Views/SettingsPage.xaml.cs:701 | 待逐项行为验收 |
| settings | runtime-C# | 密度  | launcher/Views/SettingsPage.xaml.cs:719 | 待逐项行为验收 |
| settings | runtime-C# | API 接入 | launcher/Views/SettingsPage.xaml.cs:1826 | 待逐项行为验收 |
| settings | runtime-C# | 模型服务 | launcher/Views/SettingsPage.xaml.cs:2146 | 待逐项行为验收 |
| settings | runtime-C# | 接口地址 | launcher/Views/SettingsPage.xaml.cs:2147 | 待逐项行为验收 |
| settings | runtime-C# | 模型名 | launcher/Views/SettingsPage.xaml.cs:2148 | 待逐项行为验收 |
| settings | runtime-C# | API Key | launcher/Views/SettingsPage.xaml.cs:2149 | 待逐项行为验收 |
| settings | runtime-C# | 深度思考 | launcher/Views/SettingsPage.xaml.cs:2179 | 待逐项行为验收 |
| settings | runtime-C# | 服务商 | launcher/Views/SettingsPage.xaml.cs:2321 | 待逐项行为验收 |
| settings | runtime-C# | 模型 | launcher/Views/SettingsPage.xaml.cs:2322 | 待逐项行为验收 |
| settings | runtime-C# | 看图 Key | launcher/Views/SettingsPage.xaml.cs:2325 | 待逐项行为验收 |
| settings | runtime-C# | 启用语音识别 | launcher/Views/SettingsPage.xaml.cs:2469 | 待逐项行为验收 |
| settings | runtime-C# | 语音服务 | launcher/Views/SettingsPage.xaml.cs:2486 | 待逐项行为验收 |
| settings | runtime-C# | 启用搜索 API | launcher/Views/SettingsPage.xaml.cs:2555 | 待逐项行为验收 |
| settings | runtime-C# | 跟随主模型 | launcher/Views/SettingsPage.xaml.cs:2562 | 待逐项行为验收 |
| settings | runtime-C# | deepseek | launcher/Views/SettingsPage.xaml.cs:2634 | 待逐项行为验收 |
| settings | runtime-C# | zhihu | launcher/Views/SettingsPage.xaml.cs:2637 | 待逐项行为验收 |
| settings | select | 模型服务 | launcher/Views/SettingsPage.xaml.cs:2146 | 待逐项行为验收 |
| settings | text | 接口地址 | launcher/Views/SettingsPage.xaml.cs:2147 | 待逐项行为验收 |
| settings | select | 模型名 | launcher/Views/SettingsPage.xaml.cs:2148 | 待逐项行为验收 |
| settings | secret | API Key | launcher/Views/SettingsPage.xaml.cs:2149 | 待逐项行为验收 |
| settings | num | 温度 | launcher/Views/SettingsPage.xaml.cs:2163 | 待逐项行为验收 |
| settings | num | 最多 token | launcher/Views/SettingsPage.xaml.cs:2164 | 待逐项行为验收 |
| settings | num | 频率惩罚 | launcher/Views/SettingsPage.xaml.cs:2166 | 待逐项行为验收 |
| settings | num | 在场惩罚 | launcher/Views/SettingsPage.xaml.cs:2167 | 待逐项行为验收 |
| settings | num | 请求超时(ms) | launcher/Views/SettingsPage.xaml.cs:2169 | 待逐项行为验收 |
| settings | bool | 深度思考 | launcher/Views/SettingsPage.xaml.cs:2180 | 待逐项行为验收 |
| settings | select | 服务商 | launcher/Views/SettingsPage.xaml.cs:2321 | 待逐项行为验收 |
| settings | text | 接口地址 | launcher/Views/SettingsPage.xaml.cs:2323 | 待逐项行为验收 |
| settings | select | 模型 | launcher/Views/SettingsPage.xaml.cs:2322 | 待逐项行为验收 |
| settings | num | 超时(毫秒) | launcher/Views/SettingsPage.xaml.cs:2324 | 待逐项行为验收 |
| settings | secret | 看图 Key | launcher/Views/SettingsPage.xaml.cs:2325 | 待逐项行为验收 |
| settings | bool | 启用语音识别 | launcher/Views/SettingsPage.xaml.cs:2469 | 待逐项行为验收 |
| settings | select | 语音服务 | launcher/Views/SettingsPage.xaml.cs:2476 | 待逐项行为验收 |
| settings | secret | 语音接口 Key | launcher/Views/SettingsPage.xaml.cs:2490 | 待逐项行为验收 |
| settings | text | 接口地址 | launcher/Views/SettingsPage.xaml.cs:2491 | 待逐项行为验收 |
| settings | text | 语音模型 | launcher/Views/SettingsPage.xaml.cs:2492 | 待逐项行为验收 |
| settings | num | 识别超时(ms) | launcher/Views/SettingsPage.xaml.cs:2496 | 待逐项行为验收 |
| settings | num | 最长语音(秒) | launcher/Views/SettingsPage.xaml.cs:2497 | 待逐项行为验收 |
| settings | bool | 启用搜索 API | launcher/Views/SettingsPage.xaml.cs:2555 | 待逐项行为验收 |
| settings | bool | 跟随主模型 | launcher/Views/SettingsPage.xaml.cs:2562 | 待逐项行为验收 |
| settings | multiselect | 搜索 API 列表 | launcher/Views/SettingsPage.xaml.cs:2580 | 待逐项行为验收 |
| settings | secret | DeepSeek Key | launcher/Views/SettingsPage.xaml.cs:2636 | 待逐项行为验收 |
| settings | secret | Access Secret | launcher/Views/SettingsPage.xaml.cs:2639 | 待逐项行为验收 |
| settings | num | 每日上限 | launcher/Views/SettingsPage.xaml.cs:2640 | 待逐项行为验收 |
| settings | secret | 管理员口令 | launcher/Views/SettingsPage.xaml.cs:208 | 待逐项行为验收 |
| settings | num | 有效期（分钟） | launcher/Views/SettingsPage.xaml.cs:210 | 待逐项行为验收 |
| settings | bool | 被点名时回复 | launcher/Views/SettingsPage.xaml.cs:359 | 待逐项行为验收 |
| settings | bool | 允许偶尔插话 | launcher/Views/SettingsPage.xaml.cs:360 | 待逐项行为验收 |
| settings | num | 插话概率 | launcher/Views/SettingsPage.xaml.cs:104 | 待逐项行为验收 |
| settings | num | 两次回复冷却(秒) | launcher/Views/SettingsPage.xaml.cs:105 | 待逐项行为验收 |
| settings | slider | 每分钟最多回几条 | launcher/Views/SettingsPage.xaml.cs:106 | 待逐项行为验收 |
| settings | bool | 主人在群里说话永远回 | launcher/Views/SettingsPage.xaml.cs:107 | 待逐项行为验收 |
| settings | num | 接话后保持参与(分钟) | launcher/Views/SettingsPage.xaml.cs:108 | 待逐项行为验收 |
| settings | num | 冷场多久算结束(分钟) | launcher/Views/SettingsPage.xaml.cs:109 | 待逐项行为验收 |
| settings | num | 连续消息等待(毫秒) | launcher/Views/SettingsPage.xaml.cs:110 | 待逐项行为验收 |
| settings | num | 群聊最多等待(毫秒) | launcher/Views/SettingsPage.xaml.cs:111 | 待逐项行为验收 |
| settings | text | 微信文件保存位置 | launcher/Views/SettingsPage.xaml.cs:115 | 待逐项行为验收 |
| settings | num | 多久没消息算去忙(秒) | launcher/Views/SettingsPage.xaml.cs:116 | 待逐项行为验收 |
| settings | multiline | 这些会话永不回复 | launcher/Views/SettingsPage.xaml.cs:117 | 待逐项行为验收 |
| settings | num | 同时处理几个会话 | launcher/Views/SettingsPage.xaml.cs:118 | 待逐项行为验收 |
| settings | num | 单个会话最多积压几条 | launcher/Views/SettingsPage.xaml.cs:119 | 待逐项行为验收 |
| settings | text | 搜索城市 | launcher/Views/SettingsPage.xaml.cs:124 | 待逐项行为验收 |
| settings | bool | 聊天只读工具 | launcher/Views/SettingsPage.xaml.cs:125 | 待逐项行为验收 |
| settings | bool | 允许 Agent 搜网 | launcher/Views/SettingsPage.xaml.cs:126 | 待逐项行为验收 |
| settings | multiline | 允许自动查询的插件 ID | launcher/Views/SettingsPage.xaml.cs:127 | 待逐项行为验收 |
| settings | num | 搜索超时(毫秒) | launcher/Views/SettingsPage.xaml.cs:128 | 待逐项行为验收 |
| settings | bool | 解析聊天里的链接 | launcher/Views/SettingsPage.xaml.cs:129 | 待逐项行为验收 |
| settings | num | 链接超时(毫秒) | launcher/Views/SettingsPage.xaml.cs:130 | 待逐项行为验收 |
| settings | num | 链接缓存(分钟) | launcher/Views/SettingsPage.xaml.cs:131 | 待逐项行为验收 |
| settings | bool | 提供环境信息 | launcher/Views/SettingsPage.xaml.cs:135 | 待逐项行为验收 |
| settings | bool | 加载群聊关系 | launcher/Views/SettingsPage.xaml.cs:136 | 待逐项行为验收 |
| settings | bool | 群聊发言对象检查 | launcher/Views/SettingsPage.xaml.cs:137 | 待逐项行为验收 |
| settings | bool | 自动记忆快照 | launcher/Views/SettingsPage.xaml.cs:138 | 待逐项行为验收 |
| settings | bool | 启动时清理媒体缓存 | launcher/Views/SettingsPage.xaml.cs:139 | 待逐项行为验收 |
| settings | sliderInput | 对话预算(token) | launcher/Views/SettingsPage.xaml.cs:143 | 待逐项行为验收 |
| settings | text | 时区 | launcher/Views/SettingsPage.xaml.cs:144 | 待逐项行为验收 |
| settings | text | 监听地址 | launcher/Views/SettingsPage.xaml.cs:145 | 待逐项行为验收 |
| settings | selectnum | 本机端口 | launcher/Views/SettingsPage.xaml.cs:146 | 待逐项行为验收 |
| settings | select | 日志级别 | launcher/Views/SettingsPage.xaml.cs:147 | 待逐项行为验收 |
| settings | num | 媒体缓存保留几天 | launcher/Views/SettingsPage.xaml.cs:148 | 待逐项行为验收 |
| settings | num | 媒体缓存上限(MB) | launcher/Views/SettingsPage.xaml.cs:149 | 待逐项行为验收 |
| settings | select | 主题 | launcher/Appearance.cs:276 | 待逐项行为验收 |
| settings | file | 背景图片 | launcher/Appearance.cs:277 | 待逐项行为验收 |
| settings | select | 背景填充 | launcher/Appearance.cs:281 | 待逐项行为验收 |
| settings | slider | 背景模糊 | launcher/Appearance.cs:278 | 待逐项行为验收 |
| settings | slider | 背景透明度 | launcher/Appearance.cs:279 | 待逐项行为验收 |
| settings | slider | 面板不透明度 | launcher/Appearance.cs:280 | 待逐项行为验收 |
| settings | bool | 莫奈取色 | launcher/Appearance.cs:282 | 待逐项行为验收 |
| settings | color | 主题色 | launcher/Appearance.cs:284 | 待逐项行为验收 |
| settings | color | 遮罩色 | launcher/Appearance.cs:285 | 待逐项行为验收 |
| settings | color | 文字色 | launcher/Appearance.cs:286 | 待逐项行为验收 |
| settings | bool | 文字描边 | launcher/Appearance.cs:283 | 待逐项行为验收 |
