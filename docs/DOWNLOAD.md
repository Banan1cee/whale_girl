# 下载鲸鲸（Download）

## 官方下载

**官方安装包渠道 [GitHub Releases](https://github.com/whalegirl12/whale_girl/releases)**

迁移前安装的启动器仍会从旧仓库检查更新。请从上面的新仓库手动下载已发布的 Windows 安装包并覆盖安装一次。覆盖前请备份配置和数据。若安装的是临时预览版 4.99.99，改用正式版也需要手动下载。

| 文件 | 说明 |
| --- | --- |
| `whale-girl-<版本>-setup.exe` | Windows 安装包；当前源码的打包流程内置 Node、CPython 3.12 与 Flutter 运行库，无需另装运行环境 |
| `SHA256SUMS.txt` | 安装包的 SHA-256 校验值 |

## 本地源码与覆盖安装

当前本地源码版本为 `4.5.2`，不等于同版本安装包已经公开发布。Windows 主线按 `4.4`（Flutter 启动器）和 `4.5`（表情包）记录；Linux 与 Docker 使用独立版本线。请核对 Release 标签、附件版本和校验值，不按源码版本猜测下载地址。

当前源码中的安装向导支持再次运行安装包：默认沿用原目录，也允许选择新目录。覆盖前备份 `data/` 和 `config.json`；更换位置后需自行迁移配置与数据。启动器需要同级 DLL 和 `launcher_runtime/`，不要单独移动 `WhaleLauncher.exe`。

旧 Rust/GTK Linux 启动器和打包工作流已移除。Flutter Linux 工程、统一
Runtime Supervisor、`bridge_linux/`、systemd 和 Docker 代码基线已恢复；Linux
正式支持仍要求在 Ubuntu 24.04 和目标微信版本上完成实机认证。macOS 微信桥接
当前不可用，不把源码支持等同于已验证的发行包。部署与验收见
[Linux 部署说明](linux-deployment.md)。

## 代码签名

当前发行包**尚未签名**，Windows 会提示「未知发布者」。签名申请与策略见 [docs/CODE_SIGNING_POLICY.md](CODE_SIGNING_POLICY.md)。

### 校验下载

```powershell
Get-FileHash .\whale-girl-<版本>-setup.exe -Algorithm SHA256   # 将 <版本> 替换为下载文件版本，对照 SHA256SUMS.txt
```

## 其它安装方式

想自己跑源码（macOS / Linux / 想改代码）见 [CONTRIBUTING.md](../CONTRIBUTING.md)，
需要 Node.js 18+；接微信还需要 Python 3.12。
