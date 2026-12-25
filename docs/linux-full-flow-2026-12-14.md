# Linux Docker 全流程检查（2026-12-14）

本轮从 Windows 开发机驱动 Docker Desktop Linux/amd64，使用独立测试卷和合成配置，
对照 `linux-multi-mode-plan.md` 第 6.4 节及现有 Windows 共用管理流程检查。
测试实例没有登录真实微信账号，没有向联系人发送消息。本记录不替代正式 Linux 认证。
此前登录实测的独立记录见 `linux-docker-verification.md`，不要将其混作本轮证据。

## 基线

- 宿主源码基线：`eefb407`，加本轮 UI 探测隔离、备份和 Web 修复。
- 微信：官方 Linux `4.1.13.29`；UID/GID：`1000:1000`。
- headless 候选镜像：`whale-girl:headless-flow-v2`，
  `sha256:a800975c23a99b3a956eb3f61def5cb23898a294da73649ac3b3f9b57da3785f`。
- browser 候选镜像：`whale-girl:browser-flow-v2`，
  `sha256:84da0f84cc25bc1c176918cdf7de16e2f26da028975d35318f2a74df417b5cf6`。
- 两镜像的 `supervisor.py`、`ui_probe.py`、`backup.py`、Web `app.js` 哈希一致。
  `ui_probe.py` SHA-256：`4e9ba99245db83bbb6f64cb4697710af28af4033005033e677ec5b4ccfd1e455`。
- 基础镜像沿用本机已构建的依赖与官方微信安装；候选源码以无网络构建覆盖，
  因此本轮验证运行流程，不证明从公网全新下载构建的可重复性。
- 参考仓库：`whalegirl-linux`（`036a604`）的单次提交、结果不确定不重发、
  AT-SPI 会话和健康重启保护；`wechat-selkies`（`cbf9b69`）的持久目录、桌面独立鉴权与登录流程。
  没有运行参考仓库的发送程序或替换宿主桥接。

## 实测结果

| 检查 | headless | browser |
| --- | --- | --- |
| 管理接口流程 | 43 项通过 | 43 项通过 |
| 故障和会话重载 | 9 项通过 | 10 项通过 |
| 插件实际安装、设置、Web 启停和卸载 | 6 项通过 | 6 项通过 |
| Python Linux 回归 | 202 项通过 | 202 项通过 |
| Node 插件管理回归 | 11 项通过 | 11 项通过 |
| 只读运行验收脚本 | 包括二维码通过 | 包括二维码、桌面鉴权和串流进程通过 |
| 停写后容器重建 | 配置、人设、设置哈希一致；卷文件属主正确 | 同左 |

另有 11 项重建、双向模式切换和 Windows 测试备份迁入检查全部通过；
上述实际接口、故障、插件和持久化检查合计 128 项。
Windows 主机上的共用远程控制台回归 24 项、Linux Web 回归 11 项通过；
迁移选项和语音不可用状态各增加 1 项回归。分层检查、发布检查 22 项、隐私扫描通过。
没有修改 Flutter，也没有重新构建 Windows 启动器。

接口检查覆盖未配对拒绝、跨站拒绝、动作白名单、页面读取、人设和模型保存、
Key 不回显、跨源模型配置校验、监听开关、无效端口拒绝、外观保存、独占人工控制、
未登录时禁止恢复、二维码、停业务后管理入口保留、离线修改、启动后读取、
应用运行配置、重载后二维码、脱敏备份检查及恢复、七条迁移路线预检。
语音页通过的含义是明确显示不可用，没有把语音业务判为通过。

故障注入实际终止 bridge、web、kernel，以及 browser 的 stream：
每个组件消耗一次重启额度，kernel 更换后 bridge 也更换。
两种模式各连续重建会话三次并重新取得二维码；微信退出时健康降级，
由显式重启恢复。所有恢复后 `autoAllowed=false`。

插件检查使用合成的 1 级 Wasm ZIP：本地管理器安装、保存设置，
Web 列表读取、启用、停用和卸载。不涉及市场投稿、联网安装或外部插件。
202 项 Python 和 11 项插件回归在两个镜像中以只读根文件系统、无网络、
临时可写测试目录运行。

浏览器实际检查 12 个导航页，人设保存刷新后保留，二维码图片可显示，
备份路径保留在页面，迁移目标默认有效。390、768、1440 像素宽度没有横向溢出，
未出现 pageerror。Selkies 鉴权后显示 1440×900 微信桌面，鼠标打开网络代理设置并返回。
页面交互与故障注入应串行，避免测试自身重启 Web、轮换配对或重建会话干扰浏览器。

重建校验在停止业务写入后记录哈希，再重建并比对；运行中备份、页面保存和重建
不能并行比较同一文件。模式切换串行复用同一组测试卷，源容器停止后才启动目标。
Windows 迁入使用本机 Python 备份器生成的合成便携包，只验证人设和设置数据，
不代表真实旧版 Windows 目录、微信登录态或所有插件都已迁移。

## 本轮修复

1. 获取二维码后重建 Xvfb，再次截图可能使 Supervisor 因原生 GDK 连接失效退出。
   登录状态、登录操作、截图和恢复前 UI 检查改为短时子进程，每次继承当前会话环境；
   子进程崩溃、超时或无效结果按错误返回，恢复检查失败时保持暂停。
2. 脱敏备份把 `[REDACTED]` 恢复为非空 API Key，管理页误报已有凭据。
   新备份清空敏感字段，恢复后要求重新配置。
3. 迁移下拉框默认值与选项不匹配，Windows 到 Docker 无法直接提交。
   统一默认 Docker 路线，并为 browser 到 headless 映射专用路线。
4. Linux 语音页调用 Windows 专用控制动作并返回 409。
   现在显示尚未接通且不提供可操作的语音控件；语音功能仍是缺项。

## 未完成项

| 计划要求 | 当前边界 |
| --- | --- |
| 微信真实业务 | 本轮未扫码登录；真实收发、群 @、图片、表情、语音、提醒投递及数据库回读待实测 |
| 模型设置 | 保存和脱敏已验证；Web 尚缺完整连接测试，未请求真实模型 |
| 人设与记忆 | 人设编辑已验证；完整创建、导入导出和记忆管理未覆盖，不能宣称与 Flutter 等价 |
| 插件市场 | 本地管理器与 Web 已安装列表启停卸载可用；Web 在线安装、完整权限确认和设置入口仍缺 |
| 系统管理 | Docker 重建、备份和模式切换可用；真实 Ubuntu systemd 开机启动与权限待验证 |
| 迁移 | 七路线做了预检；实际跨主机、真实旧 Windows 数据及原生 Linux 迁移待验证 |
| 长期运行 | 没有七天稳定性证据，不生成正式支持认证 |

## 本地复查

测试容器为 `whale-flow-headless-v2` 和 `whale-flow-browser-v2`。
管理页分别发布到回环端口 `29788`、`29789`；browser 桌面为 `24001`，独立 basic auth。
只有这些测试容器和测试卷用于故障、重建与迁移，其他运行实例未被重建。

```sh
docker exec -u 1000 whale-flow-headless-v2 python3 -B installer/linux/verify-runtime.py --expect-profile server-headless --require-qr
docker exec -u 1000 whale-flow-browser-v2 python3 -B installer/linux/verify-runtime.py --expect-profile server-browser --require-qr
node tests/linux-migration-console.test.js
node tests/linux-voice-console.test.js
python -B -m unittest discover -s tests -p 'test_bridge_linux_ui_probe.py'
python -B -m unittest discover -s tests -p 'test_bridge_linux_backup.py'
```

本机忽略目录 `artifacts/linux-full-flow/` 保留 Dockerfile、接口/故障/插件/迁移脚本、
脱敏结果 JSON 和 Playwright 截图。二维码截图为临时登录证据，不进入 Git、备份或正式报告附件。
