<div align="center">

<img src="app/src/main/res/drawable-nodpi/jingjing.png" width="118" alt="鲸鲸">

# 鲸鲸 Android

**公开测试中 · 目前仍在测试阶段，尚非正式版**

**在手机上独立运行的微信文字回复助手**

[下载 0.8.1 测试版](https://github.com/whalegirl12/whale_girl_android/releases/tag/v0.8.1)　·　[首次设置](docs/TESTING.md)　·　[设备兼容](docs/COMPATIBILITY.md)　·　[常见问题](docs/HELP.md)　·　[Windows 版](https://github.com/whalegirl12/whale_girl)

</div>

> **测试前请注意**　开启自动回复后，鲸鲸会把符合规则的文字发给你配置的模型，并使用当前微信账号真实发送。第一次请只选择一个知情同意的测试私聊。使用前请阅读[权限与数据说明](docs/PRIVACY.md)。

## 下载

| 安装包 | 适合的设备 | 大小 |
| --- | --- | ---: |
| **[通用版](https://github.com/whalegirl12/whale_girl_android/releases/download/v0.8.1/WhaleGirl-0.8.1.apk)** | 不确定芯片架构时选这个，包含 ARM 和 x86 的 32 位、64 位库 | 39.6 MB |
| **[ARM64 版](https://github.com/whalegirl12/whale_girl_android/releases/download/v0.8.1/WhaleGirl-0.8.1-arm64-v8a.apk)** | 支持 `arm64-v8a` 的安卓手机，下载体积更小 | 17.9 MB |

两个包功能、签名和七套人设相同，**任选一个**。无需加入仓库即可下载。只建议在备用设备和知情同意的会话中试用。[鲸鲸官网](https://wgirl.zyyc.cc/downloads/#android) · [文件校验值](https://github.com/whalegirl12/whale_girl_android/releases/download/v0.8.1/SHA256SUMS.txt) · [版本记录](docs/CHANGELOG.md)

已在 **OPPO Reno Ace · Android 12 · 微信 8.0.81** 上验证过同系列版本的私聊、群聊和来回切换。请保持竖屏，平板横屏暂不支持。原生鸿蒙 5 及以上暂不支持。安装前请查看[设备与系统要求](docs/COMPATIBILITY.md)。

新装默认开启增强记忆，最近 60 轮，对话预算 10,000 Token。同一会话的近期问答和相关旧对话摘录可能随来信发给所选模型，增加用量。可在「设置 → 对话与回复」调整或关闭。[了解记忆设置](docs/GUIDE.md#记忆和人设)

## 安装和升级

**检查更新提示「暂无正式版」**　0.7.x 和早期 0.8.0（构建 38）会跳过公开测试版。请先从上方下载一个安装包并手动覆盖安装一次。从 0.8.0 构建 39 起，可在「关于 → 检查更新」查找后续的公开测试版。

**已经配置过鲸鲸**　保存修改、暂停回复并关闭 TalkBack，直接覆盖安装同签名的 0.8.1（构建 46）。请核对服务连接、记忆设置和回复名单，切勿卸载或清除数据。

**首次使用**　请先保持 TalkBack 关闭，按引导完成四步。

1. **设备检查**　允许「鲸鲸 · 微信通知助手」读取通知，开启「鲸鲸 · 微信自动发送」无障碍服务。等两项都已连接、Google TalkBack 已识别后再继续。遇到问题可点右上角「日志」。
2. **连接 AI**　选择服务商和模型，填写自己的 API Key。不要把密钥发给他人。
3. **选择一个会话**　填微信好友备注，或填完整群名和自己的群昵称。群聊默认仅在被 @ 时回复。人设和更多会话可稍后修改。
4. **确认配置**　核对模型与回复对象，点「完成」回到首页。此时只保存设置。音量键提示仅自动弹出一次，以后在「教程 → 音量键图解」查看。

准备好实发后，点图解中的「核对回复名单」或状态页的「启用自动回复」。核对名单、数据使用和模型费用后，再点「确认并启用」。授权会保留。

保持手机竖屏、亮屏解锁，在鲸鲸状态页开启 Google TalkBack。看到「等待微信通知」后，请测试对象发一条新文字。

**同时长按音量＋和音量－约 3 秒**，可开启或关闭 TalkBack。首次使用请先在系统「无障碍 → TalkBack → 快捷方式」绑定音量键。机型不同，菜单和按键操作可能有差异。 [Google 操作说明](https://support.google.com/accessibility/answer/6007100?hl=zh-Hans)

**暂停**　点悬浮窗的「×」或关闭 TalkBack。日常也使用读屏的用户，测试结束后请在状态页取消自动回复授权。

**设备自查**　先在设置中搜索 Google TalkBack。部分 nova 5 Pro 和红魔手机反馈没有预装。Redmi K60 Pro（澎湃 OS 3.05）有成功反馈。平板请锁定竖屏，微信使用单栏，暂不支持横屏或双栏。

**反馈问题**　记下故障时间，关闭 TalkBack，点「诊断 → 导出诊断日志」或从教程进入。预览后保存 TXT，附上操作步骤私发维护者。没有读屏也能导出。请勿在公开 Issue 附完整日志。[日志与隐私](docs/PRIVACY.md#诊断日志)

## 聊天时会发生什么

| 场景 | 鲸鲸的处理方式 |
| --- | --- |
| 同一个人继续发消息 | 留在当前聊天，通过微信提供的无障碍控件读取新文字，主流程无需 OCR 或专用键盘。 |
| 另一个群里有人 @ 你 | 符合规则的新通知触发切换。最多勾选五个会话，按顺序操作一个微信窗口。 |
| 每个群想用不同风格 | 每个会话分别设置人设、主人称呼和触发方式。群聊默认仅 @，也可设为全部、关键词或暂停。 |
| 想让鲸鲸记得前文 | 0.8.1 构建 46 新装默认开启增强记忆，最近 60 轮、10,000 Token。同一会话的近期问答会自动带入。[记忆设置](docs/GUIDE.md#记忆和人设) |
| 长回复把输入框撑高 | 0.8.1 会先分句，再核对每一条右侧气泡。若中途有新来信或草稿变化，会停止剩余分条。 |

### 人设与模型

随包内置 **鲸鲸标准版、白璃、宅女鲸鲸、大肥鱼、鲸鲸有性子版、贴吧老油子、吵架大赛**。可以为会话追加设定，也可以自定义人设。后两套语气较强，建议先在测试会话里确认效果。

内置 DeepSeek、智谱 GLM、通义千问和硅基流动的接口配置，也可使用兼容 Chat Completions 的 HTTPS 接口。模型可用性和费用取决于你的服务商。

## 帮助与开发

| 使用鲸鲸 | 参与开发 |
| --- | --- |
| [安装、升级与首次回复](docs/TESTING.md) | [工程结构、测试和打包](docs/BUILD.md) |
| [悬浮窗、会话记忆与旧版功能](docs/GUIDE.md) | [贡献指南](CONTRIBUTING.md) |
| [不回复、草稿卡住、无法切换](docs/HELP.md) | [提交问题](https://github.com/whalegirl12/whale_girl_android/issues/new/choose) |
| [权限、模型请求与记录清理](docs/PRIVACY.md) | [版本记录](docs/CHANGELOG.md) |

基于 [鲸鲸 / Whale Girl](https://github.com/Banan1cee/whale_girl) 修改。感谢 @Banan1cee、@xmuzhou、@Muzi0336。图标原创角色作者为上善无形，二创图标随本项目使用。工程采用 [AGPL-3.0-only](LICENSE)，详见[署名与素材说明](docs/NOTICE.md)和[第三方许可](app/src/main/assets/licenses/)。
