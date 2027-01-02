# 下载鲸鲸（Download）

## 官方下载

**官方安装包渠道 [GitHub Releases](https://github.com/Banan1cee/whale_girl/releases)**

迁移前安装的启动器仍会从旧仓库检查更新。请从上面的新仓库手动下载已发布的 Windows 安装包并覆盖安装一次。覆盖前请备份配置和数据。若安装的是临时预览版 4.99.99，改用正式版也需要手动下载。

| 文件 | 说明 |
| --- | --- |
| `whale-girl-<版本>-setup.exe` | Windows 安装包；当前源码的打包流程内置 Node、CPython 3.12 与 Flutter 运行库，无需另装运行环境 |
| `whale-girl-<版本>-slim.exe` | Windows 精简升级包。仅在运行库与上一正式版一致时提供，供启动器检查更新时选用。手动安装请用完整包 |
| `SHA256SUMS.txt` | 安装包的 SHA-256 校验值 |

如果该版只提供 `-setup.exe`，请直接用它覆盖安装到原目录。完整包会一并更新 Node、Python、桥接依赖和 FFmpeg。跨版本升级时，即使新版有精简包，启动器也会根据本机运行库决定能否复用。

## 本地源码与覆盖安装

源码当前开发版本以根目录 `package.json` 为准，不等于同版本安装包已经公开发布；已公开发布版本以 [GitHub Releases](https://github.com/Banan1cee/whale_girl/releases) 和根目录 `release-manifest.json` 为准。Windows 主线更新记录见 [docs/CHANGELOG.md](CHANGELOG.md)，Linux 与 Docker 使用独立版本线（[Linux](linux/CHANGELOG.md) / [Docker](docker/CHANGELOG.md)）。请核对 Release 标签、附件版本和校验值，不按源码版本猜测下载地址。

当前源码中的安装向导支持再次运行安装包：默认沿用原目录，也允许选择新目录。覆盖前备份 `data/` 和 `config.json`；更换位置后需自行迁移配置与数据。启动器需要同级 DLL 和 `launcher_runtime/`，不要单独移动 `WhaleLauncher.exe`。

Linux 提供 Flutter Linux 工程、统一 Runtime Supervisor、`bridge_linux/`、systemd 与 headless / browser Docker；正式支持仍要求在 Ubuntu 24.04 和目标微信版本上完成实机认证。macOS 微信桥接当前不可用，不把源码支持等同于已验证的发行包。部署与验收见 [Linux 部署说明](linux-deployment.md)。

## 分平台检查更新

Windows 在启动器左下角点「检查更新」。以下操作适用于当前开发版，已发布的旧启动器可能只提供部分选项。[查看更新弹窗示例](images/flutter-windows-update.png)

1. 点「立即更新」。若该版提供精简包且本机运行库标识和关键文件匹配，鲸鲸会优先使用精简包，此时也可点「下载完整包」。需要更新运行库或精简包不可用时，鲸鲸会自动使用完整包。
2. 鲸鲸对 GitHub 和内置镜像自动测速，选择支持分片的最快来源。下载从 4 路并发开始，提速明显时逐步增加，最多 32 路。增加连接没有明显提速或下载中断时，会减少并发。当前源不支持分片或分片校验失败时，自动尝试下一个源。所有源均不可用时会提示失败。安装包校验值只取自 GitHub 对应版本的正式附件。
3. 通过校验的安装包保留在 Windows 系统“下载”文件夹。安装助手就绪后鲸鲸退出，请确认 Windows 管理员授权。安装成功并核对版本后，鲸鲸会自动打开。
4. 如果取消授权或安装失败，重新打开鲸鲸，点「检查更新」→「继续安装」，也可点「打开下载目录」定位安装包。启动器会再次核对官方校验值，匹配的安装包无需重下。也可以在下载目录手动运行已核验的安装包，选择原安装位置。确认更新成功后可自行删除安装包。

Linux 桌面端只提示有桌面文件的版本。服务端运行 `whale-linux check-update`，Docker 在部署目录运行 `docker compose exec whale-girl whale-linux check-update`。两者显示当前版本、最新正式版及对应下载地址，不自动重启服务。Docker 完整包用于在线部署，解压后运行 docker-start.cmd 或 docker-start.sh。升级时在原部署目录调用精简包中的 docker-update.cmd 或 docker-update.sh，保留 .env 和原有数据卷。请先核对 SHA256SUMS.txt 并备份数据。升级失败会尝试恢复旧镜像，镜像回退无法撤销应用已经写入的数据。源码开发者可以使用 docker compose up -d --build。

## 代码签名

当前发行包**尚未签名**，Windows 会提示「未知发布者」。签名申请与策略见 [docs/CODE_SIGNING_POLICY.md](CODE_SIGNING_POLICY.md)。

### 校验下载

```powershell
Get-FileHash .\whale-girl-<版本>-setup.exe -Algorithm SHA256   # 将 <版本> 替换为下载文件版本，对照 SHA256SUMS.txt
```

## 其它安装方式

想自己跑源码（macOS / Linux / 想改代码）见 [CONTRIBUTING.md](../CONTRIBUTING.md)，
需要 Node.js 22+（推荐 24.24.0）；接微信还需要 Python 3.12。
