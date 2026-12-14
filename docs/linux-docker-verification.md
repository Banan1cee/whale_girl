# Linux Docker 验收记录

验收日期：2026-12-14。平台：Docker Desktop Linux/amd64；官方 WeChat Linux
`4.1.13.29` deb SHA-256：`d5b21c6e21186a58b2c2fd41712a4ef90f9452735931a6b8500e85c5b0913b0b`。

| 项目 | headless | browser |
| --- | --- | --- |
| Compose 镜像 | `whale-girl:headless-local` (`sha256:93e0e64fa0117034a3e46a449ec5c56c527e76a9d3c1e7d0771d0bde6a0703ad`) | `whale-girl:browser-local` (`sha256:03b208c22ba03f5fb5582562b0f03bd32affffcb95234257518cbe84c66338e4`) |
| Profile / 微信版本 | `server-headless` / `4.1.13.29` | `server-browser` / `4.1.13.29` |
| 验收脚本 | 通过：Supervisor、Xvfb、D-Bus、PulseAudio、管理页、登录状态、二维码 PNG | 通过以上检查，以及桌面鉴权、串流进程 |
| 桌面人工操作 | 不提供完整桌面 | Selkies 1440×900；实际鼠标打开微信网络代理页并返回登录页 |
| 故障恢复 | 微信被终止后健康状态降级；显式重启恢复微信和二维码；自动发送保持暂停 | bridge、web、stream 被终止后均由 Supervisor 重启；自动发送保持暂停 |
| 重建持久化 | 配置 SHA-256 与 `/data` 测试标记重建前后一致 | 配置 SHA-256 与 `/data` 测试标记重建前后一致 |
| Linux 测试 | Python Linux 套件 181 项通过，无跳过 | Python Linux 套件 181 项通过，无跳过 |

测试以 UID 1000 运行，
仅为套件预建可写的 `artifacts/bridge-linux-tests` 隔离目录；生产源码权限不变。

原生 server 包 `whale-linux-server-4.6.0.tar.gz` 由 Linux 容器脚本构建，包内包含
与 Docker 相同的 Supervisor、Xvfb/PulseAudio 会话及 `verify-runtime.py`，并在独立
Docker 容器中启动包内 runtime、成功返回二维码验收。它证明共享 Linux 包可运行，
不替代原生发行版的 systemd 开机启动和权限验收。

另外用 `XDG_RUNTIME_DIR=/run`、UID 1000 和仅归该用户所有的 `/run/whale-girl`
复现 systemd 目录布局，确认私有音频服务使用自有运行目录后可以启动。

管理页在当前开发机只发布到 `127.0.0.1:8788`；browser 桌面发布到
`127.0.0.1:13001`，另设 basic auth。两个管理页未配对访问均返回 401。
电脑远程使用应通过 SSH 隧道访问，不要直接暴露端口。

尚未完成：手机微信扫码及手机确认、登录后授权会话操控、真实消息收发与数据库
回读、语音实际采集、真实 Ubuntu systemd 部署、跨主机卷迁移和七天稳定性。
因此此记录不是账号登录或 Linux 正式支持认证。
