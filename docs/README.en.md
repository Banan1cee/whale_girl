<p align="center"><a href="../README.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · <strong>English</strong> · <a href="README.ko.md">한국어</a></p>

<p align="center">
  <img src="images/readme/welcome-en.webp" alt="Welcome to our README!" width="430">
</p>

<h1 align="center">Whale Girl · 鲸鲸</h1>

<p align="center">An AI companion for WeChat that runs on your computer, remembers your stories and replies with stickers.</p>

<p align="center">
  <a href="https://github.com/Banan1cee/whale_girl/releases/latest"><img src="https://img.shields.io/github/v/release/Banan1cee/whale_girl" alt="GitHub Release"></a>
  <a href="https://github.com/Banan1cee/whale_girl/actions/workflows/tests.yml"><img src="https://github.com/Banan1cee/whale_girl/actions/workflows/tests.yml/badge.svg?branch=main" alt="CI"></a>
  <a href="https://github.com/Banan1cee/whale_girl/stargazers"><img src="https://img.shields.io/github/stars/Banan1cee/whale_girl?style=flat-square&amp;label=Stars" alt="GitHub Stars"></a>
  <a href="../LICENSE"><img src="https://img.shields.io/badge/License-AGPL%20v3-blue.svg" alt="AGPL-3.0-only"></a>
</p>

<p align="center"><a href="https://github.com/Banan1cee/whale_girl/releases/latest"><strong>Download for Windows</strong></a> · <a href="https://wgirl.zyyc.cc/">Website</a> · <a href="接入微信.md">Setup guide</a> · <a href="https://github.com/Banan1cee/whale_girl/issues">Report an issue</a></p>

## Whale Girl is home

<img align="right" width="166" src="images/readme/thanks.webp" alt="Thank you for staying with us">

When the repository went offline, I wasn’t sure how many of you would find us again. I wondered whether anyone would still want to help me raise this little whale after we moved.

I’m especially grateful to everyone who came back to tell me when something still didn’t work. Sometimes I thought I’d fixed a bug. You installed the patch, tried it a few times, then returned with screenshots and logs. “The first message went through. Leave it a while and it gets stuck again.” Others found installers for newcomers, walked them through setup or followed us to the temporary repository to keep writing code and submitting pull requests.

You came here to raise a fish. Somehow you ended up helping me fix one, too. Thank you for sticking around.

It feels good to bring Whale Girl home. It feels even better to see you here.

— Banan1cee

> **Our main repository is back.** [4.6.3.1](https://github.com/whalegirl12/whale_girl/releases/tag/windows-v4.6.3.1) was the last release in the temporary repository. Visit [Banan1cee/whale_girl](https://github.com/Banan1cee/whale_girl) for updates, bug reports and pull requests.

## Quick start

Use Windows 10 or 11 with WeChat 4.x. Start with a spare account, run both apps at the same privilege level, and choose a simple path like `D:\WhaleGirl`. Non-ASCII paths can interfere with automation.

1. Download `whale-girl-<version>-setup.exe` from [Releases](https://github.com/Banan1cee/whale_girl/releases/latest). Choose the full installer for your first installation.
2. Open **Whale Girl** from the desktop. In **Settings**, select a model and enter an API key if required.
3. In **WeChat Bridge**, select the signed-in account and click **Start**.
4. When **Status** shows both the kernel and bridge running, send “Hi!” to that account from another WeChat account.
5. Open **Persona → Add owner** and select that conversation. You can link more than one owner.

Choose DeepSeek, GLM, SiliconFlow, Qwen, Doubao, OpenCode, or an OpenAI-compatible API. Local services such as Ollama can run without a key if they allow unauthenticated requests.

> **Upgrading from 4.6.3 or earlier?** Click **Check for updates**. If nothing appears, back up `data/` and `config.json`, quit Whale Girl and run the [full installer](https://github.com/Banan1cee/whale_girl/releases/latest) in the same directory.

## What can Whale Girl do?

<img align="right" src="images/readme/cheer.webp" width="136" alt="Whale Girl cheering you on">

**In the group chat**

> **You**　@Whale Girl, I got the job!<br>
> **Whale Girl**　Who said they had no chance yesterday? Save me a seat at the party!

| Feature | What it does |
| --- | --- |
| WeChat group replies | Replies to @-mentions and her name, and stays out of unrelated arguments |
| Memory | Remembers owner facts and compresses old group conversations |
| Stickers | Automatic sending is off by default. The picker matches meanings across built-in stickers and enabled packs. |
| Moments | Reads the selected account’s local cache and lets you like, comment or copy text manually |
| Diary | Writes at most one Markdown entry per day to `data/diary/YYYY/MM-DD.md` |
| Voice | Transcribes incoming voice (DeepSeek ASR or Alibaba Cloud) and offers voice replies through BreezeBlue, MiniMax, or SiliconFlow |
| Search | Model-driven search agent: official `deepseek-flash` uses native search, DeepSeek Pro follows the DeepSeek search API, Qwen 3.7/3.8/4.0 use Qwen server-side search, and other models use saved DS/Qwen search backends or local Bing/360 |
| Group admin | A linked owner can mute, unmute or switch models after verifying the admin passphrase in a direct chat |
| Personas, reminders, and check-ins | Customize and share personas, configure reminders and proactive messages |
| Diagnostics | Built-in logs, account checks, UIA self-test, and update checks |

<details>
<summary><strong>Teach her your own stickers</strong></summary>

1. Start the kernel and enable stickers. Select an image in the launcher and write what it means, or confirm that the vision service can describe it. You can also put files in a category folder.
2. To share a pack, enter its ID, version, author and usage rights. The exported ZIP includes the original files, descriptions and local search vectors. Check them before sharing. Exporting does not publish the pack.
3. Preview and install a ZIP from the sticker page, or browse **Marketplace → Stickers**. Each pack supports 1–200 images, up to 4 MiB each and 16 MiB per ZIP.
4. Enabled packs join your local library for meaning-based selection. Updates need the same ID and author with a higher three-part version. Disabling or removing a pack keeps your own images and annotations.

[Create and share sticker packs](表情包制作与分享.md)

</details>

## Plugins and themes

Browse [Muzi0336/WG-plugins](https://github.com/Muzi0336/WG-plugins) in the marketplace or import a compatible ZIP with **Install locally**. In **Installed**, open a plugin’s settings to configure it. Plugins have four permission levels. Standalone themes can change navigation, controls and wallpaper independently. Check the author and permissions before enabling either.

To build a plugin, theme or sticker pack with a coding assistant, install [whale-plugin-author](https://github.com/Muzi0336/WG-plugins/tree/main/scripts/skills/whale-plugin-author) in that assistant. The [author guide](插件作者入门.md) includes the command and a prompt you can copy.

## Updates, shutdown and recovery

- **Check for updates** reads `release-manifest.json`, downloads the official installer and checks its SHA-256 digest. Back up `data/` and `config.json` first. If you move the installation, move your data separately.
- Click **Stop** before closing the launcher. If processes remain after exit, run `powershell -File scripts\stop-all.ps1` from the installation folder. This creates `data\PAUSED` to prevent a restart.
- Reopen `WhaleLauncher.exe` and click **Start** to clear the pause marker.

<details>
<summary><strong>Included components and mobile control</strong></summary>

The Windows installer includes Node.js, Python 3.12, `wechatauto` and the Flutter runtime. Voice replies use Python/WinRT. There is no separate .NET Desktop or `npm install` step. Keep the EXE, DLLs and `launcher_runtime/` together.

The [mobile console](../tools/remote-console/README.md) uses its own port. Connect both devices to the same Tailscale network and run both desktop apps as a standard Windows user. The desktop launcher uses a [named pipe](架构总览.md#本地连接) for its managed kernel.

</details>

## Configuration

<img align="right" src="images/readme/settings.webp" width="120" alt="Whale Girl winks as she adjusts a slider">

Values in `data/settings.json` take precedence over `config.json`. Set an administrator passphrase in **Settings**. A linked owner must verify it in a direct chat to use moderation commands. This is separate from Windows administrator privileges.<br clear="right">

| Field | Meaning |
| --- | --- |
| `provider` / `deepseek.apiKey` | Model provider and key |
| `persona.master.names` / `persona.master.wxids` | Owner names and internal WeChat IDs (WXIDs) |
| `gateway.wechat.inboundToken` | Change the default bridge token |
| `group.requireAt` | Whether group messages must @ the bot first |
| `chat.privateMaxChars` | Reply length limit |
| `diary.enabled` / `diary.time` | Daily diary switch and generation time |

The full field list is in [`docs/设置说明.md`](./设置说明.md). Owner and admin rules are explained there as well.

[Configuration template](../config/config.example.json)

## Linux and Docker preview

The Linux build includes a runtime supervisor, CLI, Flutter and web controls, Xvfb, systemd and two Docker editions. See the [Ubuntu 24.04 validation record](linux-deployment.md) for the current support status.

For `linux/amd64` containers, install Docker with Compose and extract the source archive containing `compose.yaml`. Existing installations should [check their volumes first](linux-deployment.md#docker-upgrade). The visual edition lets you scan the login QR code and use WeChat in a browser.

- On Windows, start Docker Desktop and double-click `docker-start.cmd`.
- On Linux, run `sh docker-start.sh` in the project root.

The first build downloads WeChat and its dependencies. Press `Y` to create a pairing key, open the address printed in the terminal (usually `http://127.0.0.1:8788/`) and paste `pairingKey`. See [Docker setup](linux-deployment.md#5-docker) for remote access and headless mode.

## Documentation

Most linked guides are in Chinese.

| Document | Contents |
| --- | --- |
| [`docs/设置说明.md`](./设置说明.md) | All configuration fields and admin commands |
| [`docs/人设打包与分享.md`](./人设打包与分享.md) | Persona settings, prompts, and data-only sharing |
| [`docs/接入微信.md`](./接入微信.md) | WeChat bridge, UIA elevation, multi-account notes |
| [`docs/日记功能.md`](./日记功能.md) | Diary behavior and troubleshooting |
| [`docs/朋友圈实现.md`](./朋友圈实现.md) | Moments cache, reading, and manual interaction |
| [`docs/搜索模块.md`](./搜索模块.md) | Search sources and relevance rules |
| [`docs/维护手册.md`](./维护手册.md) | Recovery, logs, backup, and factory reset |
| [`docs/架构总览.md`](./架构总览.md) | Kernel, bridge, launcher, and data flow |
| [Linux and Docker](linux-deployment.md) | Installation, migration, backup and validation |
| [`docs/打包与签名.md`](./打包与签名.md) | Build, packaging, signing, and release steps |
| [`docs/插件作者入门.md`](./插件作者入门.md) | Download the official plugin-author skill for a coding AI |
| [`docs/插件市场规范.md`](./插件市场规范.md) | Marketplace install, permissions, source checks, and risk |
| [`docs/插件安全检测.md`](./插件安全检测.md) | What marketplace checks and traceability can prove |
| [`docs/插件下载指南.md`](./插件下载指南.md) | Install, update, enable, and remove plugins |
| [`docs/CHANGELOG.md`](./CHANGELOG.md) | Complete Windows main-line history, including 4.4 Flutter and 4.5 stickers |
| [`docs/linux/CHANGELOG.md`](./linux/CHANGELOG.md) | Independent Linux release line |
| [`docs/docker/CHANGELOG.md`](./docker/CHANGELOG.md) | Independent Docker release line |

## Development

<img align="right" src="images/readme/coding.webp" width="118" alt="Whale Girl in round glasses, typing away">

See [CONTRIBUTING.md](../CONTRIBUTING.md) for building and releasing. The kernel uses CommonJS with no runtime npm dependencies. Run `npm test` and `npm run ci`. Individual tests can be run with `node tests/<name>.test.js`. [Regression coverage](回归测试覆盖对照.md)

<details>
<summary><strong>Project structure and local data</strong></summary>

```
whale-girl/                        # repository layout
├─ server.js                       # HTTP server and webhooks
├─ WhaleLauncher.exe               # the only GUI entry point
├─ package.json
├─ release-manifest.json
├─ README.md                       # Simplified Chinese overview
├─ CONTRIBUTING.md
├─ AGENTS.md
├─ LICENSE
├─ .gitignore
├─ .gitattributes
├─ .github/                        # CI and releases
├─ config/
│  └─ config.example.json          # configuration template
├─ src/                            # Node.js kernel
│  ├─ adapters/                    # outbound integrations
│  ├─ core/                        # decisions and parsing
│  ├─ http/                        # routes and security gates
│  ├─ infra/                       # configuration and infrastructure
│  ├─ llm/                         # model client
│  ├─ memory/                      # memory and token budget
│  ├─ persona/                     # persona and prompts
│  ├─ pipeline/                    # message orchestration
│  └─ services/                    # stateful services
├─ bridge/                         # Python bridge
├─ bridge_linux/                   # Linux bridge source
├─ launcher/                       # historical WPF reference
├─ launcher_flutter/               # Flutter launcher source
├─ installer/                      # Inno Setup (bundled compiler)
├─ scripts/                        # build and maintenance scripts
├─ assets/                         # persona presets and lexicons
├─ docs/                           # documentation
├─ website/                        # static project site
├─ vendor/                         # pinned wechatauto source
└─ tests/                          # tests
```

Keep these locally generated files out of Git — `data/` (keys, memory, logs), `runtime/` (bundled Node and Python), `artifacts/` (build output), and `config.json` (local configuration).

</details>

## Security and privacy

<img align="right" src="images/readme/privacy.webp" width="132" alt="Whale Girl holds a padlock and gestures for quiet">

When you use a cloud model, the conversation context needed for replies is sent to the provider you configure.

### Third-party plugin disclaimer

Community plugins are developed and maintained by their respective authors. Marketplace listing, checksums, scans or reviews do not guarantee that a plugin is free of malware or vulnerabilities, and do not constitute a security endorsement. Local ZIP packages have not gone through marketplace submission checks.

Plugins may cause privacy leaks, data loss, crashes, unintended messages, account restrictions or third-party service charges. Check the source, version and permissions, back up important data and test carefully before enabling a plugin. Stop or uninstall suspicious plugins and report the plugin ID and version. Uninstalling cannot undo messages already sent or data already disclosed.

To the extent permitted by applicable law, third-party plugins are provided as-is without additional warranties from the Whale Girl project or marketplace maintainers. Liability remains subject to applicable law and any express agreement. This notice does not waive users' statutory rights or exclude liabilities that cannot legally be excluded, and does not replace security controls or review. Read the [full plugin disclaimer](./插件免责声明.md), also available inside the marketplace.

- In HTTP mode, the API binds to `127.0.0.1:8787` by default. **Never expose it to the internet** as there is no login layer.
- `data/` and `config.json` are git-ignored. Never commit API keys, WeChat IDs, group IDs, or chat history.
- The bridge uses UI automation and reads the local WeChat database. It does not patch WeChat or inject code, but it may still violate WeChat's terms of service. Use it at your own risk.
- Replies are generated by a model. Be careful with automatic replies in public groups. All management commands require the admin spell.
- Privacy policy: [`docs/PRIVACY.md`](./PRIVACY.md).

## Downloads and signing

Only download installers from [GitHub Releases](https://github.com/Banan1cee/whale_girl/releases). Checksums and verification commands are in [`docs/DOWNLOAD.md`](./DOWNLOAD.md).

Current release builds are **not signed yet**, so Windows may show "Unknown publisher". Verify `SHA256SUMS.txt` from the release before installing. The signing policy is in [`docs/CODE_SIGNING_POLICY.md`](./CODE_SIGNING_POLICY.md). The privacy policy is in [`docs/PRIVACY.md`](./PRIVACY.md).

## Acknowledgements

- **Character author 上善无形** — the Whale Girl icon is a derivative work based on their original character. See [`docs/NOTICE.md`](./NOTICE.md).
- **[wechatauto-replica](https://github.com/fanyuantaier/wechatauto-replica)** (Apache-2.0) — Windows WeChat 4.x automation library. A pinned copy lives in `vendor/wechatauto/`. Build-time and runtime patches are kept outside the upstream source.
- **[wxauto](https://github.com/cluic/wxauto)** (Apache-2.0) — the original Windows WeChat automation project whose approach inspired `wechatauto-replica`.
- **[VB-CABLE](https://vb-audio.com/Cable/)** — virtual audio cable used by optional voice sending. The installer only ships the official driver installer.

## License

**AGPL-3.0-only** — see [LICENSE](../LICENSE). Commercial use is allowed, but modified versions distributed or offered over a network must provide the complete corresponding source. Keep the attribution in [`docs/NOTICE.md`](./NOTICE.md).

---

<p align="center">
  <img src="images/readme/farewell.webp" width="150" alt="Whale Girl waves goodbye with a little whale in the surf"><br>
  Thanks for reading. See you in the group chat!
</p>
