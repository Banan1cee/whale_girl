# 编译与验证

[首页](../README.md) · [参与贡献](../CONTRIBUTING.md) · [更新记录](CHANGELOG.md)

## 工程导航

| 位置 | 用途 |
| --- | --- |
| [应用源码](../app/src/main/java/cn/whalegirl/mobile/) | MainActivity 管理界面，TalkBackLink 处理启停，GroupDesk、GroupDriver 和 GroupQueue 处理会话切换及收发。 |
| [内置人设](../app/src/main/assets/roles.json) | 七个预设使用固定 ID，升级时保留卡片引用。 |
| [测试](../tests/) | JVM 检查、模拟微信控件和发送条件、记忆与联动测试。 |
| [脚本](../scripts/) | PowerShell 独立构建、签名、校验和本地测试。 |

## Windows 构建

工程使用 Java 和 Android 原生 View，包含 ONNX Runtime Android 1.22.0 和 PP-OCRv4 移动端中文识别模型，无需运行时下载。可在 Android Studio 打开本目录，选择 Android SDK 35、AGP 8.9.2、Gradle 8.11.1 和 JDK 17。未附带 Gradle Wrapper。也可用本次实际使用的独立脚本构建。

在 Windows、PowerShell 7、JDK 17 或 25、Android SDK Platform 35 与 Build Tools 35.0.0 环境下，在工程目录执行以下命令。请将 SDK 路径改成你的安装位置。

```powershell
.\scripts\test.ps1
.\scripts\build.ps1 -Sdk 'D:\Android\Sdk'
.\scripts\build.ps1 -Sdk 'D:\Android\Sdk' -Abi arm64-v8a
```

测试脚本会下载并校验仅在测试期使用的 org.json 20240303。也可通过 `-JsonJar` 提供本地文件。模型测试用进程内模拟 HTTPS 连接，无需密钥。安装包在 `build/standalone`，脚本在该目录新建或复用本地调试签名文件。构建结束或失败时清理本次生成的随机临时目录，签名文件保留。请勿将测试证书用于发布。不同签名的 APK 无法直接覆盖安装，卸载会清除本机设置和草稿。

分别生成通用 APK 和只含 ARM64 库的 APK。自建签名与仓库内测包不同，请使用独立测试设备。向外分发前请核对构建产物、来源和签名。仓库不提供签名私钥。

## 核对发布构建

0.8.1 构建 46 的两套产物共用业务代码。主机测试覆盖 801 项版本检查、引导、升级、配置、人设与诊断、79 项记忆、93 项发送、16 项画面、4,214 项多会话与触控、55 项 TalkBack 联动，共 5,258 项检查。模拟测试无法替代手机端真实收发。

### 诊断重排

「核对气泡」记录填字前行数、当前行数、相同尾行数、核对条件、第几条和总数。核对条件为按位组合的数值。1 表示可以识别末行，2 表示来自左侧，4 表示符合当前待发条件，8 表示输入框上下边界改变，16 表示本轮草稿归属成立，32 表示末行控件一致，64 表示有唯一发送按钮，128 表示通过历史回显恢复会话。日志不输出聊天文字或控件标识。

构建 42 增加「输入框遮挡」事件，数值表示微信列表是否接受了系统滚动请求。接受请求不代表实际送达。设备上的 `bottom` 依次统计接受滚动次数、重新核对后点击次数。未看到本机回显时不会发送下一段。

OPPO Reno Ace 群聊的固定草稿试验中，12 字和 23 字仍能识别原来的末条气泡，48 字和 56 字使末行被裁切。向最新消息滚动一次，两次都恢复了原气泡。测试组件未点击发送。不同屏幕尺寸和字号会影响这个结果。

构建 43 中，`resume` 的三个数依次表示按已发气泡找回位置的次数、确认在列表底部后重新开始监听的次数、完整核对剩余可见记录后继续分条的次数。模拟场景覆盖第三段填字后从 6 行变为 5 行、五段按序送出后连续两条来信、已发气泡延迟显示、旧历史重复和手工修改草稿。另有 24 组私聊与群聊时序测试，在输入框清空和新气泡出现之间插入不同延迟，覆盖重复内容。另做 160 轮固定随机种子的时序模拟，覆盖 1,038 段合成回复、120 轮两句连续来信、40 轮跨会话切换，其中 3 轮通知入口过期，改用列表找到目标。仅有滚动成功或回显计数无法证明对端收到。

构建 44 在「滚动复核」事件和 `alignment` 中记录恢复判断。1 表示滚动请求已接受，2 表示仍有向前滚动操作，4 表示列表控件改变，8 表示原目标和草稿均可确认，16 表示末行上移，32 表示全部可见行逐一匹配，64 表示可见行中有无法识别的记录，128 表示已通过滚动后的核对。最终点击和回显另计。

新增 OPPO 失败记录的模拟回放。第一段填入后，可见记录从 10 行变成 8 行，8 行都能核对，系统仍提供向前滚动操作。构建 43 在此处清理未发草稿。新测试分别模拟私聊首段遮挡、群聊九段逐次遮挡，以及会话切换、草稿修改、重复记录、插入消息和控件替换。

构建 46 的记忆测试覆盖新装默认开启增强记忆、最近 60 轮与 10,000 Token 预算，以及旧版升级、保留用户设置、同名群聊与私聊隔离、自动补全已确认问答、去重、清除后不恢复和损坏记录保护。模拟故事通过请求构造检查。日志中的 `recentIncluded` 是最近一次请求附带的完整近期问答轮数，不包含旧对话摘要或相关片段，不表示服务商已接受请求。

## 离线模型与许可证

- [ONNX Runtime Android 1.22.0](https://repo.maven.apache.org/maven2/com/microsoft/onnxruntime/onnxruntime-android/1.22.0/) 来自 Maven Central。独立构建脚本会先校验 AAR，再打入原生库。Gradle 使用同一份本地 AAR。
- [RapidOCR 的官方模型清单](https://github.com/RapidAI/RapidOCR/blob/main/python/rapidocr/default_models.yaml) 提供 [PP-OCRv4 中文移动端识别模型](https://www.modelscope.cn/models/RapidAI/RapidOCR/resolve/v3.10.0/onnx/PP-OCRv4/rec/ch_PP-OCRv4_rec_mobile.onnx)。工程从模型元数据直接读取字表，使用 CPU 推理。
- 第三方许可和说明位于 [app/src/main/assets/licenses](../app/src/main/assets/licenses/)，原项目许可不覆盖这些第三方组件。
