# Linux Docker 验收记录

> 下表为早期分端口部署的验收记录。当前可视化版和轻量版只发布一个管理端口，安装与配对步骤见[部署说明](linux-deployment.md#5-docker)。

验收日期：2026-12-14。平台：Docker Desktop Linux/amd64；官方 WeChat Linux
`4.1.13.29` deb SHA-256：`d5b21c6e21186a58b2c2fd41712a4ef90f9452735931a6b8500e85c5b0913b0b`。

| 项目 | headless | browser |
| --- | --- | --- |
| Compose 镜像 | `whale-girl:headless-local` (`sha256:915977cced1d20ad1379a918f326e3b63cf6a98f8858efc0563e275839cb6a0b`) | `whale-girl:browser-local` (`sha256:834abdc34e931721dc0357ce0039ef4a326fe61b6344184b7e0ba03ba66f3b2d`) |
| Profile / 微信版本 | `server-headless` / `4.1.13.29` | `server-browser` / `4.1.13.29` |
| 验收脚本 | 通过：Supervisor、Xvfb、D-Bus、PulseAudio、管理页、登录状态、二维码 PNG | 通过以上检查，以及桌面鉴权、串流进程 |
| 桌面人工操作 | 不提供完整桌面 | Selkies 1440×900；实际鼠标打开微信网络代理页并返回登录页 |
| 本次登录修复 | 管理页实际点击记住账号的登录按钮，进入手机确认，随后进入会话列表；`--require-login` 通过 | 管理页二维码 PNG 实际显示并解码；`--require-qr` 通过 |
| 故障恢复 | 微信被终止后健康状态降级；显式重启恢复微信和二维码；自动发送保持暂停 | bridge、web、stream 被终止后均由 Supervisor 重启；自动发送保持暂停 |
| 重建持久化 | 配置 SHA-256 与 `/data` 测试标记重建前后一致 | 配置 SHA-256 与 `/data` 测试标记重建前后一致 |
| Linux 测试 | Python Linux 套件 197 项通过，无跳过 | Python Linux 套件 197 项通过，无跳过 |

测试以 UID 1000 运行，
仅为套件预建可写的 `artifacts/bridge-linux-tests` 隔离目录；生产源码权限不变。

原生 server 包 `whale-linux-server-4.6.0.tar.gz` 由 Linux 容器脚本构建，包内包含
与 Docker 相同的 Supervisor、Xvfb/PulseAudio 会话及 `verify-runtime.py`，并在独立
Docker 容器中启动包内 runtime、成功返回二维码验收。它证明共享 Linux 包可运行，
不替代原生发行版的 systemd 开机启动和权限验收。

本次重建包 SHA-256 前缀：`11dec824b180`，完整值随包保存在 `.tar.gz.sha256` 文件。
独立容器从此压缩包解压启动，`--expect-profile server-headless --require-qr` 通过。
记住账号登录、可见控件状态判断及窗口几何校验均在共享 Python 模块中，未分叉 Docker 实现。
管理页刷新同时更新状态与操作按钮，已验证 1440×900 和 390×844，无页面横向溢出。
登录操作后 `autoAllowed=false`、`recoveryRequired=true`，未自动恢复发送。

另外用 `XDG_RUNTIME_DIR=/run`、UID 1000 和仅归该用户所有的 `/run/whale-girl`
复现 systemd 目录布局，确认私有音频服务使用自有运行目录后可以启动。

管理页在当前开发机只发布到 `127.0.0.1:8788`；browser 桌面发布到
`127.0.0.1:13001`，另设 basic auth。两个管理页未配对访问均返回 401。
电脑远程使用应通过 SSH 隧道访问，不要直接暴露端口。

尚未完成：本次 browser 账号扫码登录、登录后授权聊天操控、真实消息收发与数据库
回读、语音实际采集、真实 Ubuntu systemd 部署、跨主机卷迁移和七天稳定性。
headless 账号登录已实测；此记录不是消息收发完成或 Linux 正式支持认证。
