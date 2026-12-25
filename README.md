<p align="center"><strong>简体中文</strong> · <a href="docs/README.zh-TW.md">繁體中文</a> · <a href="docs/README.ja.md">日本語</a> · <a href="docs/README.en.md">English</a> · <a href="docs/README.ko.md">한국어</a></p>

<p align="center">
  <img src="docs/images/readme/welcome.webp" alt="欢迎来看 README！" width="430">
</p>

<h1 align="center">鲸鲸 Whale Girl</h1>

<p align="center">住在你电脑里的 AI 微信伙伴，会接梗、记事，还会发表情包。</p>

<p align="center">
  <a href="https://github.com/Banan1cee/whale_girl/releases/latest"><img src="https://img.shields.io/github/v/release/Banan1cee/whale_girl" alt="GitHub Release"></a>
  <a href="https://github.com/Banan1cee/whale_girl/actions/workflows/tests.yml"><img src="https://github.com/Banan1cee/whale_girl/actions/workflows/tests.yml/badge.svg?branch=main" alt="CI"></a>
  <a href="https://github.com/Banan1cee/whale_girl/stargazers"><img src="https://img.shields.io/github/stars/Banan1cee/whale_girl?style=flat-square&amp;label=Stars" alt="GitHub Stars"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-AGPL%20v3-blue.svg" alt="AGPL-3.0-only"></a>
</p>

<p align="center"><a href="https://github.com/Banan1cee/whale_girl/releases/latest"><strong>下载 Windows 安装包</strong></a> · <a href="https://wgirl.zyyc.cc/">官网</a> · <a href="docs/接入微信.md">使用指南</a> · <a href="https://github.com/Banan1cee/whale_girl/issues">反馈问题</a></p>

## 鲸鲸回家了

<img align="right" width="166" src="docs/images/readme/thanks.webp" alt="谢谢你一直陪着鲸鲸">

仓库打不开的那段时间，我心里其实挺没底的。换了地址，我不知道还有多少人能找到鲸鲸，也不知道大家还愿不愿意陪我继续折腾这条鱼。

这段时间，我最想谢谢的，是那些遇到问题之后还愿意回来告诉我一声的朋友。有时候我以为修好了，你们装上补丁，试了几轮，又带着截图和日志回来，告诉我第一条能发了，过一会儿还是会卡。还有人在群里帮新人找安装包、一步步教他们配置，也有人跟到临时仓库，继续写代码、提 PR。

大家明明只是想养条鱼，最后却陪我一起修了这么久的鱼。谢谢你们这段时间的不离不弃。

今天终于把鲸鲸接回来了。能重新打开这个仓库，我很开心。更开心的是，回来还能见到你们。

—— Banan1cee

> **主仓库已恢复。** [4.6.3.1](https://github.com/whalegirl12/whale_girl/releases/tag/windows-v4.6.3.1) 是临时仓库的最后一个版本。今后请到 [Banan1cee/whale_girl](https://github.com/Banan1cee/whale_girl) 下载更新、反馈问题或提交代码。

## 快速开始

准备一台 Windows 10 或 11 电脑，登录微信 4.x，建议先用小号试聊。微信和鲸鲸用相同权限打开。安装路径尽量只用英文和数字，例如 `D:\WhaleGirl`。

1. 打开 [Releases](https://github.com/Banan1cee/whale_girl/releases/latest)，下载并运行 `whale-girl-<版本>-setup.exe`。首次安装选完整包。
2. 双击桌面上的「鲸鲸」，在「设置」里选择模型，按需填写 API Key。
3. 打开「微信桥接」，选中刚登录的微信账号，点击「启动」。
4. 在「状态」里确认内核和桥接都已运行。换另一个微信号给它发一句「在吗？」。
5. 收到回复后，到「人设 → 添加主人」选中刚才的私聊。可以绑定多位主人。

支持 DeepSeek、智谱 GLM、硅基流动、通义千问、豆包、OpenCode 和兼容 OpenAI 的服务。也可以接入 Ollama 等本地服务，无需鉴权时可留空密钥。

> **从旧版升级**　如果还在用 4.6.3 或更早版本，请点击「检查更新」。没有提示时先备份 `data/` 和 `config.json`，退出鲸鲸后用[主仓库完整包](https://github.com/Banan1cee/whale_girl/releases/latest)覆盖安装到原目录。

## 鲸鲸会做什么？

<img align="right" src="docs/images/readme/cheer.webp" width="136" alt="鲸鲸欢呼「太棒了！」">

**群聊示例**

> **你**　@鲸鲸，我面试过了！<br>
> **鲸鲸**　昨天是谁说自己肯定没戏的？今晚庆功宴，给我留个座！

| 功能 | 行为 |
| --- | --- |
| 微信群回复 | 被 @ 或叫到名字时接话，话题结束后停下来。可以把长回复拆成几条短消息 |
| 记忆 | 保存主人相关事实，压缩旧群聊，并在识别失败时避免猜测 |
| 表情包 | 自动发送默认关闭。新装和升级后均默认按含义选图。内置图片自带标注，自己添加的图可在启动器中手写含义或确认后调用看图服务。也可以导入带图意和向量的 ZIP，或从插件市场安装表情资源包 |
| 朋友圈 | 读取当前账号的本地缓存，支持手动点赞、评论和复制文案 |
| 日记 | 每天最多生成一篇，保存到 `data/diary/YYYY/MM-DD.md` |
| 语音 | 把收到的语音转成文字，可选 BreezeBlue、MiniMax 或硅基流动发送语音 |
| 联网搜索 | 可用模型原生搜索、DeepSeek、知乎、Bing 或 360，还能查热榜、读链接正文 |
| 群管理 | 绑定微信 ID 的主人在私聊验证口令后，可禁言、解禁或切换模型 |
| 人设、提醒与主动搭话 | 自定义人设和提示词，按需设置提醒和主动搭话 |
| 诊断 | 提供日志、账号检查、UIA 自检和更新检查 |

<details>
<summary><strong>想把自己的表情包也教给鲸鲸？</strong></summary>

[表情包制作与分享](docs/表情包制作与分享.md)介绍单图标注、本地匹配测试、分享格式和更新方式。

1. 启动内核并开启表情包。在启动器的表情包页选择图片，补齐每张图的画面或含义。手动放进分类文件夹和从启动器添加的图片都可以使用。
2. 制作资源包时填写编号、版本、作者和来源授权。导出的 ZIP 包含图片原文件、当前标注和本地检索向量。分享前请核对图片和文字是否适合公开。导出不会自动投稿。
3. 收到 ZIP 后可在表情包页预览并确认安装，也可以在「插件市场 → 表情包」浏览和安装。每包可放 1 到 200 张图，每张最多 4 MiB，ZIP 最多 16 MiB。
4. 按含义选图时，启用的资源包会与原图库一起检索。更新使用相同编号和作者、更高的三段版本号。停用或卸载不会删除个人图库里的原图和手写标注。

</details>

## 插件与主题

插件市场从 [Muzi0336/WG-plugins](https://github.com/Muzi0336/WG-plugins) 获取目录和安装包。已经下载的兼容 ZIP 可以在「插件市场 → 从本地安装」导入。

普通插件使用 1 至 4 级权限模型。独立主题不参与插件分级，可以覆盖启动器页面样式、导航、控件和壁纸。安装或启用前请确认来源、权限和插件说明。

使用编码 AI 制作插件、主题或表情资源包时，可以安装官方 [whale-plugin-author skill](https://github.com/Muzi0336/WG-plugins/tree/main/scripts/skills/whale-plugin-author)。具体安装命令和提示词见 [插件作者入门](docs/插件作者入门.md)。

## 更新、停止与恢复

- **检查更新**　在启动器中点击「检查更新」。程序会读取 `release-manifest.json`，下载官方安装包，校验 SHA-256 后覆盖安装。`data/` 和 `config.json` 默认保留。
- **正常停止**　点击「停止」，然后关闭启动器。内核与桥接会一起退出。
- **清理残留进程**　关闭启动器后如仍有进程，可运行 `powershell -File scripts\stop-all.ps1`。脚本会写入 `data\PAUSED`，阻止服务自动重启。
- **恢复运行**　重新打开 `WhaleLauncher.exe` 并点击「启动」，暂停标记会被清除。

<details>
<summary><strong>安装包里有什么？如何使用手机控制台？</strong></summary>

安装包自带 Node.js 运行时、Python 3.12、`wechatauto` 和 Flutter 运行库。语音发送使用包内的 Python/WinRT 链路，不依赖 .NET 桌面运行时，也不需要额外执行 `npm install`。

升级时可以直接再次运行安装包。向导会沿用原安装目录，也允许更换位置。升级或迁移前请备份 `data/` 和 `config.json`。更换安装目录后，需要自行迁移配置与数据。`WhaleLauncher.exe`、同级 DLL 和 `launcher_runtime/` 必须一起保留。

手机远程控制台使用独立端口，安装与配对步骤见 [远程控制说明](tools/remote-console/README.md)。手机和电脑需加入同一个 Tailscale 网络。使用手机控制时，以普通 Windows 权限打开微信和鲸鲸。Windows 桌面自管内核默认使用[命名管道](docs/架构总览.md#本地连接)。

</details>

## 配置

<img align="right" src="docs/images/readme/settings.webp" width="120" alt="鲸鲸眨着眼调节滑块">

启动器写入 `data/settings.json` 的值优先于 `config.json`。微信管理命令需要先在「设置 → 管理员魔咒」保存口令，再由绑定微信 ID 的主人在私聊验证。不需要 Windows 管理员权限。

大部分配置可在启动器「设置」页完成。高级用户也可以直接编辑 `config.json`。配置模板见 [config/config.example.json](config/config.example.json)，本地 `config.json` 已被 `.gitignore` 忽略。

| 字段 | 用途 |
| --- | --- |
| `provider` / `deepseek.apiKey` | 模型服务商与 API Key |
| `persona.master.names` / `persona.master.wxids` | 主人名称与微信内部 ID（WXID） |
| `gateway.wechat.inboundToken` | 微信桥接令牌，建议修改默认值 |
| `group.requireAt` | 群聊中是否必须先 @ 才会触发 |
| `chat.privateMaxChars` | 私聊回复长度上限 |
| `diary.enabled` / `diary.time` | 自动日记开关与生成时间 |

完整字段、默认值和主人/管理员规则见 [设置说明](docs/设置说明.md)。

## Linux 与 Docker（试用）

Linux 代码基线提供统一 Runtime Supervisor、CLI、Flutter/Web 控制入口、Xvfb、systemd 和 headless/browser Docker。正式 Linux 支持仍以 Ubuntu 24.04 实机认证记录为准，详见 [Linux 部署与验收](docs/linux-deployment.md)。

准备好支持 Linux 容器的 Docker 和 Compose 插件，下载并解压包含 `compose.yaml` 的源码。**首次建议使用可视化版**，可在同一网页里扫码、管理和操作微信。已使用旧版 Compose 的用户请先看[保留原数据的步骤](docs/linux-deployment.md#docker-upgrade)。

- Windows 打开 Docker Desktop，双击根目录的 `docker-start.cmd`。
- Linux 在源码根目录运行 `sh docker-start.sh`。

等控制台就绪后，按 `Y` 生成配对密钥，打开终端显示的地址（默认 `http://127.0.0.1:8788/`），粘贴 `pairingKey` 的值。首次构建会联网下载依赖和微信，无需手填安装包地址或校验值。仅支持 `linux/amd64`，远程连接、切换轻量版和常见报错见 [Docker 安装说明](docs/linux-deployment.md#5-docker)。

## 文档

| 文档 | 内容 |
| --- | --- |
| [设置说明](docs/设置说明.md) | 全部配置项和管理员命令 |
| [人设打包与分享](docs/人设打包与分享.md) | 人设、提示词设置与纯数据打包分享 |
| [接入微信](docs/接入微信.md) | 微信桥接、UIA 提权与多账号说明 |
| [日记功能](docs/日记功能.md) | 日记行为和故障排查 |
| [朋友圈实现](docs/朋友圈实现.md) | 朋友圈缓存、读取与手动互动 |
| [搜索模块](docs/搜索模块.md) | 搜索来源与相关性规则 |
| [维护手册](docs/维护手册.md) | 日志、备份、自救和恢复出厂 |
| [架构总览](docs/架构总览.md) | 内核、桥接、启动器与数据流 |
| [Linux 部署与验收](docs/linux-deployment.md) | Profile、CLI、systemd、Docker、备份、迁移和认证门禁 |
| [打包与签名](docs/打包与签名.md) | 构建、打包、签名和发版步骤 |
| [插件作者入门](docs/插件作者入门.md) | 下载官方插件作者 skill |
| [插件市场规范](docs/插件市场规范.md) | 安装、授权、来源校验与风险 |
| [插件安全检测](docs/插件安全检测.md) | 市场检查与溯源能够证明什么 |
| [插件下载指南](docs/插件下载指南.md) | 安装、更新、启用与卸载插件 |
| [更新记录](docs/CHANGELOG.md) | Windows 主线完整版本变更（含 4.4 Flutter 与 4.5 表情包） |
| [Linux 更新记录](docs/linux/CHANGELOG.md) | Linux 独立版本线 |
| [Docker 更新记录](docs/docker/CHANGELOG.md) | Docker 独立版本线 |

## 开发

<img align="right" src="docs/images/readme/coding.webp" width="118" alt="鲸鲸戴着圆眼镜敲代码">

开发、测试、打包和发版步骤见 [CONTRIBUTING.md](CONTRIBUTING.md)。

```powershell
npm test
npm run ci
```

内核使用 CommonJS，运行时没有 npm 依赖。逐项覆盖说明见 [回归测试覆盖对照](docs/回归测试覆盖对照.md)。

<details>
<summary><strong>项目结构与本地数据位置</strong></summary>

```text
whale-girl/
├─ server.js                 # HTTP 服务与 webhook
├─ WhaleLauncher.exe         # 图形入口
├─ src/                      # Node.js 内核
├─ bridge/                   # Windows 微信桥接
├─ bridge_linux/             # Linux 桥接源码
├─ linux/                    # Linux Supervisor、CLI、systemd 与发布门禁
├─ installer/linux/          # 原生服务器、Docker 和 Selkies 部署
├─ launcher_flutter/         # Flutter 启动器源码
├─ launcher/                 # WPF 历史参考实现
├─ installer/                # Windows 安装器
├─ config/                   # 配置模板
├─ assets/                   # 人设预设与词库
├─ scripts/                  # 构建与维护脚本
├─ docs/                     # 项目文档。Linux 与 Docker 更新记录独立存放
├─ website/                  # 静态官网
├─ vendor/                   # 固定版 wechatauto
└─ tests/                    # 自动化测试
```

运行时生成的文件留在本地，包括`data/`（密钥、记忆与日志）、`runtime/`（随包运行时）、`artifacts/`（构建产物）和 `config.json`（本地配置）。

</details>

## 安全与隐私

<img align="right" src="docs/images/readme/privacy.webp" width="132" alt="鲸鲸抱着小锁，示意保密">

使用云模型时，生成回复所需的对话上下文会发送给你配置的模型服务商。

- 独立 HTTP 内核默认只监听 `127.0.0.1:8787`，没有公网登录层，不要暴露到互联网。
- 不要提交 API Key、微信号、群号、聊天记录或其他个人数据。
- 微信桥接依赖 UI 自动化和本地微信数据库读取。它不会修改微信客户端或注入代码，但仍可能违反微信使用条款，账号风险由使用者承担。
- 回复由大模型生成。公开群应谨慎启用自动回复。
- 第三方插件可能造成隐私泄露、数据损坏、异常发言、账号风险或第三方费用。市场收录与检测不构成安全担保，详见[插件免责声明](docs/插件免责声明.md)。
- 隐私政策见 [PRIVACY.md](docs/PRIVACY.md)。

## 下载与签名

只从 [GitHub Releases](https://github.com/Banan1cee/whale_girl/releases) 下载安装包。请核对 Release 中的版本、附件和 `SHA256SUMS.txt`，校验命令见 [DOWNLOAD.md](docs/DOWNLOAD.md)。

当前公开发行包尚未完成生产签名，Windows 可能显示「未知发布者」。签名规则见 [CODE_SIGNING_POLICY.md](docs/CODE_SIGNING_POLICY.md)。

## 致谢

- 鲸鲸图标的原型由 **上善无形** 创作。本项目图标是在其原创角色基础上的二创作品，详见 [NOTICE.md](docs/NOTICE.md)。
- **[wechatauto-replica](https://github.com/fanyuantaier/wechatauto-replica)**（Apache-2.0）是 Windows 微信 4.x 自动化库。固定副本位于 `vendor/wechatauto/`。
- **[wxauto](https://github.com/cluic/wxauto)**（Apache-2.0）是 Windows 微信自动化项目，为 `wechatauto-replica` 提供了思路与接口基础。
- **[VB-CABLE](https://vb-audio.com/Cable/)** 是可选的语音发送虚拟声卡。安装包只附带官方安装程序。

## 许可证

本项目使用 **AGPL-3.0-only**，见 [LICENSE](LICENSE)。允许商业使用。分发修改版或通过网络提供服务时，必须按 AGPL-3.0 提供完整对应源代码，并保留 [NOTICE.md](docs/NOTICE.md) 中的署名。

---

<p align="center">
  <img src="docs/images/readme/farewell.webp" width="150" alt="鲸鲸和小鲸鱼在浪花里挥手告别"><br>
  读到这里，辛苦啦。下次群里见！
</p>
