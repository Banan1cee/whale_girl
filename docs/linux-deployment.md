# 鲸鲸 Linux 部署与验收

> 当前状态：Docker headless/browser 已验证微信 `4.1.13.29` 启动、二维码读取、
> 网页桌面操作、组件恢复和卷持久化，详见 [Docker 验收记录](linux-docker-verification.md)。
> 真实账号登录与收发、原生 systemd 开机启动及七天稳定性仍待实测。
> 没有 `linux/bridge-certification.json` 或证据不匹配时，不得发布 Linux 正式支持版本。

## 1. Profile

统一使用三种内部模式：

| Profile | 会话 | 微信归属 | Web | 网页桌面 |
| --- | --- | --- | --- | --- |
| `desktop` | `host-x11` 或 `xvfb` | attached 或 managed | 可选 | 可选 |
| `server-headless` | `xvfb` | managed | 必须 | 关闭 |
| `server-browser` | `xvfb` | managed | 必须 | 开启 |

Linux 配置写在现有 `config.json` 的 `linux` 节中。完整模板见
[`config/config.example.json`](../config/config.example.json)。

```json
{
  "linux": {
    "schemaVersion": 1,
    "profile": "server-headless",
    "session": "xvfb",
    "wechat": {
      "mode": "managed",
      "executable": "/usr/bin/wechat"
    },
    "browserDesktop": false,
    "stream": { "manager": "supervisor" },
    "web": { "enabled": true },
    "desktop": { "closeAction": "keep-running" },
    "ports": {
      "kernel": 8787,
      "web": 8788,
      "stream": 3001
    }
  }
}
```

配置冲突会直接报错，不会自动把虚拟会话改成用户桌面，也不会启动第二个微信。

## 2. 统一 CLI

仓库内入口：

```bash
./linux/bin/whale-linux status
```

原生安装会建立 `/usr/local/bin/whale-linux`。

```bash
whale-linux init
whale-linux doctor
whale-linux start
whale-linux reload
whale-linux status
whale-linux logs --component bridge
whale-linux diagnostics
whale-linux stop
```

初始化示例：

```bash
# Ubuntu 桌面，连接用户当前 X11 会话和已打开的微信
whale-linux init --profile desktop --session host-x11 --wechat-mode attached

# Ubuntu 桌面，使用独立虚拟微信
whale-linux init --profile desktop --session xvfb --wechat-mode managed

# 原生服务器或 Docker
whale-linux init --profile server-headless --force
whale-linux init --profile server-browser --force
```

`start` 默认启动一个脱离终端的 Supervisor。排障时可前台运行：

```bash
whale-linux start --foreground
```

修改 `linux.profile`、session、端口或 restart 策略后运行：

```bash
whale-linux reload
```

`reload` 会短暂停止旧 session、内核、桥接和 Web，重新校验配置后再启动。
如果控制 socket/token 路径被改变，则拒绝进程内切换，要求从 systemd 或容器外层
重启，避免控制通道中途失效。

重复启动不会创建第二个 Supervisor。控制 socket 和 token 位于
`$XDG_RUNTIME_DIR/whale-girl/`，文件权限为 `0600`。

## 3. Ubuntu 桌面

前置条件：

- Ubuntu 24.04 x86_64。
- 官方 Linux 微信 `4.1.13.29`；安装包和 `wechat` ELF 都要自行核对 SHA-256，
  再写入认证记录。
- `DISPLAY` 和 `DBUS_SESSION_BUS_ADDRESS` 指向当前图形会话。
- AT-SPI、`xprop`、`xwininfo` 和 Qt accessibility 可用。

`host-x11 + attached` 只附着用户已启动的微信：

- Supervisor 不重启、不终止用户微信。
- 桥接退出只停止鲸鲸自身。
- 人工接管、草稿、焦点或标题不一致时暂停自动写入。

需要随图形登录自启动时：

```bash
installer/linux/desktop/install-user-service.sh
systemctl --user start whale-girl.service
```

关闭 Flutter 时读取 `linux.desktop.closeAction`：

- `keep-running`：runtime 留在后台。
- `stop-runtime`：通过控制 socket 停止 runtime。
- `ask`：关闭时选择继续后台运行或停止 runtime；取消确认则保留窗口。

Linux Flutter 的 data 目录由 `WHALE_DATA_HOME`、`XDG_DATA_HOME` 或
`$HOME/.local/share/whale-girl` 决定；内核端口从同一份 `config.json` 的
`linux.ports.kernel` 读取，不再固定使用 8787。

## 4. 原生服务器

安装：

```bash
sudo WHALE_SERVICE_USER=whale-girl \
  installer/linux/server/install.sh
```

安装器创建专用服务用户、`/opt/whale-girl`、`/etc/whale-girl`、
`/var/lib/whale-girl` 和 systemd unit。它只修改新建目录和挂载根目录的属主，
不会递归重写未知微信数据。

安装后的管理命令使用 `sudo whale-linux ...`，由包装脚本切换为服务用户，
继承与 systemd 相同的配置、数据和 socket 路径。网页停止业务保留管理通道，
CLI `stop` 和关闭窗口时的 `stop-runtime` 才关闭整个 runtime。

默认备份用于迁移；`whale-linux backup --same-machine` 额外包含本机桥接游标、
发送队列和核对记录。恢复及进程重启后自动发送保持暂停，需通过
`control-recover` 的实际状态检查；网页「微信与登录」也提供接管、释放和恢复入口。
网页恢复会先核对备份中的 Linux 运行配置；与当前会话不一致时会拒绝恢复，
需要先单独调整运行配置并重启，再恢复业务数据。

首次运行前：

1. 确认服务用户能只读访问授权的微信账号目录。
2. 运行 `sudo whale-linux doctor`。
3. 启动 `systemctl enable --now whale-girl.service`。
4. 用 `sudo whale-linux pairing` 取得临时控制台配对 Key。
5. 打开 `http://127.0.0.1:8788/`；远程访问必须放在 HTTPS 或可信反向代理后。

服务使用 `NoNewPrivileges`、`PrivateTmp`、`ProtectSystem=strict` 和显式
`ReadWritePaths`。systemd 只管理 Supervisor，内核、桥、Web 和串流仍由
Supervisor 管理，避免双重重启。

## 5. Docker

产品入口固定为两种：**轻量版**和**可视化版**。轻量版提供网页管理、扫码和配置；可视化版包含上述能力，并在同一入口内提供微信画面与人工操作，不再把远程桌面作为独立入口交付。两者是部署选择，不要求用户同时安装。

**当前实现边界：**以下 Compose 仍使用管理端口与桌面端口分别访问、分别认证，属于开发验收方式。可视化版的单地址、统一认证及画面集成尚待实现；完成前继续保留桌面鉴权。目标与验收要求见 [实施计划第 6.3 节](linux-multi-mode-plan.md#63-轻量版与可视化版入口)。

轻量版：

```bash
export WECHAT_DEB_URL="https://official.example/WeChatLinux_x86_64.deb"
export WECHAT_DEB_SHA256="<64 位 SHA-256>"
docker compose -f installer/linux/docker/docker-compose.headless.yml up -d --build
```

可视化版：

```bash
export WECHAT_DEB_URL="https://official.example/WeChatLinux_x86_64.deb"
export WECHAT_DEB_SHA256="<64 位 SHA-256>"
export SELKIES_BASE_IMAGE="ghcr.io/selkies-project/selkies/base@sha256:<digest>"
export SELKIES_BASIC_AUTH_PASSWORD="<独立密码>"
docker compose -f installer/linux/docker/docker-compose.browser.yml up -d --build
```

无显示器的 Docker 仍通过 Xvfb 运行原生微信。当前 headless/browser Docker 的
实测边界见 [Linux Docker 验收记录](linux-docker-verification.md)。两种模式的使用方式：

1. 打开 `http://127.0.0.1:8788/`。在宿主执行以下命令取得临时配对密钥：

   ```bash
   docker compose -f installer/linux/docker/docker-compose.headless.yml exec \
     -e XDG_RUNTIME_DIR=/run/whale-girl whale-girl python3 -B -m bridge_linux.cli pairing
   ```

2. 配对后进入「微信与登录」。如果显示「等待点击登录」，点击「登录当前账号」，
   再在手机微信确认；也可点击「切换为扫码登录」后显示二维码。
   显示「等待扫码」时点击「显示登录二维码」，使用手机微信扫码并确认。
   二维码只裁取微信窗口中的码区，不缓存完整桌面截图。手机确认后刷新登录状态。
3. 客户端出现登录页按钮以外的弹窗需要人工处理时，使用 `server-browser`，
   打开 `http://127.0.0.1:3001/`。默认用户名 `whale`，密码为
   `SELKIES_BASIC_AUTH_PASSWORD`；可用 `SELKIES_BASIC_AUTH_USER` 更改用户名。
   浏览器呈现同一虚拟桌面，可直接点击微信登录按钮、扫码或处理弹窗。
4. 已登录后的自动操控走 AT-SPI/X11 和串行 UI job。人工接管前使用
   `control-claim`，操作结束后释放并完成恢复检查，避免与自动发送同时操作。

browser 命令将上述 Compose 文件名替换为 `docker-compose.browser.yml`。
首次部署建议使用 browser 模式；headless 不提供完整桌面人工接管。
微信的用户目录位于 `/data`，重建容器时保留两个命名卷即可保留数据。
远程服务器可用 SSH 转发访问这两个回环端口：

```bash
ssh -L 8788:127.0.0.1:8788 -L 3001:127.0.0.1:3001 user@server
```

约束：

- 目前只承诺 `linux/amd64`。
- 微信 deb 必须提供 SHA-256；browser 默认固定 Selkies Ubuntu 26.04 基础镜像
  digest，自定义时也应指定已核对的 digest。headless 基于 Ubuntu 24.04。
- 管理控制台和网页桌面端口默认只绑定 `127.0.0.1`。
- 不挂载宿主 X11 socket、Docker 控制 socket 或个人桌面。
- `PUID/PGID` 只修正 `/config`、`/data` 挂载根目录，不递归 chown。
- browser 模式复用 Supervisor 创建的同一个 Xvfb；Selkies 不新开显示服务。
- 原生与 Docker browser 都设置 `WHALE_STREAM_MANAGER=supervisor`，让同一个
  Supervisor 管理 Selkies，复用私有 Xvfb、D-Bus 和临时目录。
- Xvfb 会话同时管理私有 PulseAudio，微信、桥接和 Selkies 继承同一音频 socket；
  宿主桌面的音频服务不受影响。

原生服务器先安装与目标系统兼容的 Selkies 二进制及其依赖，再运行
`installer/linux/selkies/install.sh`。该脚本为主服务安装 browser 模式的 systemd
drop-in；在 `/etc/whale-girl/environment` 配置独立桌面密码文件后重启主服务。
不再额外启动一个脱离主服务私有显示会话的串流服务。

两种 Docker 和原生 Linux 共用同一验收脚本，不触发消息发送：

```bash
python3 -B installer/linux/verify-runtime.py --expect-profile server-headless --require-qr
```

Docker 内通过 `docker compose exec -e XDG_RUNTIME_DIR=/run/whale-girl whale-girl`
执行同一命令；browser 的预期 profile 换为 `server-browser`。二维码已被扫码或
已经登录时不要加 `--require-qr`，登录后可使用 `--require-login`。通过这些检查
仅证明部署和登录界面链路，真实收发、数据库回读和七天稳定性仍需单独验收。

## 6. 控制权与发送

Unix socket 只接受白名单动作。人工接管使用带 owner、epoch 和过期时间的租约：

```bash
whale-linux control-claim --owner web
whale-linux control-release --owner web
whale-linux control-recover --owner cli
```

释放、超时、桥崩溃或服务重启都会进入恢复检查。账号、目标、焦点、草稿、
队列和控制权全部重新核对前，自动发送保持暂停。

发送状态：

- `pending`：允许在人工确认目标后继续。
- `sending`：提交边界已写入，禁止第二个写者。
- `confirmed`：数据库新增本人消息与发送前游标、正文/气泡匹配。
- `uncertain`：没有唯一回读证据，永不自动重发。

输入框清空、AT-SPI 返回成功或窗口状态变化都不能单独产生 `confirmed`。

## 7. 备份、恢复与迁移

```bash
whale-linux backup -o /secure/whale-linux.tar.gz
whale-linux restore /secure/whale-linux.tar.gz --preflight
whale-linux restore /secure/whale-linux.tar.gz --confirm
whale-linux migrate /secure/source.tar.gz \
  --source windows --target docker
```

默认备份包含配置、人设、记忆、插件、用户资产和运行时恢复记录，不包含：

- API Key、配对令牌、微信登录凭据
- 二维码
- socket、PID、运行锁和人工控制租约
- 日志和递归备份

恢复先校验归档版本、路径、符号链接、条目列表和 SHA-256，再写入目标。
成功恢复后 `restore-state.json` 要求重新做账号、授权和队列核对，不自动发送。

迁移矩阵覆盖计划中的六条路径，以及 Docker 轻量/可视化往返。目标端重新确认
模型、账号、插件和权限是强制步骤。

## 8. Web 控制台

Linux 复用 `tools/remote-console/` 页面的鉴权、Origin、CSRF 和设置白名单，
只把平台适配层替换为 `linux-adapter.js`：

```bash
WHALE_LINUX_RUNTIME=1 \
WHALE_CONSOLE_PORT=8788 \
node tools/remote-console/server.js --linux
```

新增页面包括：

- 微信与登录：区分点击登录、扫码和手机确认；继续受管账号登录、切换二维码、重启受管微信。
- 系统与备份：查看 profile、组件状态、创建脱敏备份、预检归档和 systemd 自启动。
  保存 Linux 运行配置后会显示“应用 runtime 配置”，确认后调用同一 `reload` 流程。
- 插件市场：Linux Web 可枚举、启停和卸载已安装插件；在线市场下载和需要完整系统
  权限的插件授权仍由本地启动器/CLI 流程完成。

二维码只从当前微信窗口裁剪二维码区域，在内存中返回；不缓存、不写日志。
若 OpenCV、NumPy 或 GDK 不可用，接口明确返回 `qr_detector_unavailable`。

## 9. 验证命令

Windows 开发机可运行：

```powershell
python -B -m unittest discover -s tests -p 'test_bridge_linux*.py' -v
node tests/linux-runtime-supervisor.test.js
node tests/linux-runtime-control.test.js
node tests/linux-profile-contract.test.js
node tests/linux-web-console.test.js
node tests/linux-deployment.test.js
node tests/linux-certification.test.js
cd launcher_flutter
flutter analyze
flutter test test/linux_runtime_client_test.dart
```

Linux 实机还需要：

```bash
dbus-run-session -- xvfb-run -a \
  python3 -B -c "from bridge_linux.session import probe_environment; print(probe_environment().as_dict())"
```

以及真实微信登录、授权私聊、群聊 @、图片、表情、语音、网页桌面双客户端互斥、
系统重启、Docker 卷迁移和七天稳定性验收。

## 10. 发布认证

发布前在冻结的候选提交上生成 `linux/bridge-certification.json`，至少记录：

- 40 位候选 commit
- 微信版本 `4.1.13.29`
- deb 和运行 ELF SHA-256
- 不少于 168 小时的连续运行时间窗
- Ubuntu X11、Wayland/XWayland、Ubuntu Xvfb、原生服务器、两种 Docker
- 故障恢复、六条迁移和环境证据
- 每个 required 功能的脱敏证据文件 SHA-256

门禁：

```bash
node linux/scripts/check-bridge-certification.js \
  --binary /usr/bin/wechat \
  --package /secure/wechat-4.1.13.29.deb
```

以下任一情况都失败：

- 功能清单仍是 `backend-only`、`certification-required` 或 `not-implemented`
- 运行二进制或安装包哈希不一致
- 时间窗不足七天
- 环境、迁移或恢复证据缺失
- 认证 commit 与 HEAD 不一致

当前代码没有伪造认证文件。Linux 正式支持状态必须在实机证据齐备后再标记。
