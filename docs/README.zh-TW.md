<p align="center"><a href="../README.md">简体中文</a> · <strong>繁體中文</strong> · <a href="README.ja.md">日本語</a> · <a href="README.en.md">English</a> · <a href="README.ko.md">한국어</a></p>

<p align="center">
  <img src="images/readme/welcome-zh-TW.webp" alt="歡迎來看 README！" width="430">
</p>

<h1 align="center">鯨鯨 Whale Girl</h1>

<p align="center">住在你電腦裡的 AI 微信夥伴，會接梗、記事，還會傳貼圖。</p>

<p align="center">
  <a href="https://github.com/Banan1cee/whale_girl/releases/latest"><img src="https://img.shields.io/github/v/release/Banan1cee/whale_girl" alt="GitHub Release"></a>
  <a href="https://github.com/Banan1cee/whale_girl/actions/workflows/tests.yml"><img src="https://github.com/Banan1cee/whale_girl/actions/workflows/tests.yml/badge.svg?branch=main" alt="CI"></a>
  <a href="https://github.com/Banan1cee/whale_girl/stargazers"><img src="https://img.shields.io/github/stars/Banan1cee/whale_girl?style=flat-square&amp;label=Stars" alt="GitHub Stars"></a>
  <a href="../LICENSE"><img src="https://img.shields.io/badge/License-AGPL%20v3-blue.svg" alt="AGPL-3.0-only"></a>
</p>

<p align="center"><a href="https://github.com/Banan1cee/whale_girl/releases/latest"><strong>下載 Windows 安裝程式</strong></a> · <a href="https://wgirl.zyyc.cc/">官網</a> · <a href="接入微信.md">使用指南</a> · <a href="https://github.com/Banan1cee/whale_girl/issues">回報問題</a></p>

## 鯨鯨回家了

<img align="right" width="166" src="images/readme/thanks.webp" alt="謝謝你一直陪著鯨鯨">

儲存庫打不開的那段時間，我心裡其實挺沒底的。換了地址，我不知道還有多少人能找到鯨鯨，也不知道大家還願不願意陪我繼續折騰這條魚。

這段時間，我最想謝謝的，是那些遇到問題之後還願意回來告訴我一聲的朋友。有時候我以為修好了，你們裝上補丁，試了幾輪，又帶著截圖和日誌回來，告訴我第一條能發了，過一會兒還是會卡。還有人在群裡幫新人找安裝程式、一步步教他們配置，也有人跟到臨時儲存庫，繼續寫程式碼、提 PR。

大家明明只是想養條魚，最後卻陪我一起修了這麼久的魚。謝謝你們這段時間的不離不棄。

今天終於把鯨鯨接回來了。能重新開啟這個儲存庫，我很開心。更開心的是，回來還能見到你們。

—— Banan1cee

> **主儲存庫已恢復。** [4.6.3.1](https://github.com/whalegirl12/whale_girl/releases/tag/windows-v4.6.3.1) 是臨時儲存庫的最後一個版本。今後請到 [Banan1cee/whale_girl](https://github.com/Banan1cee/whale_girl) 下載更新、回報問題或提交程式碼。

## 快速開始

準備一臺 Windows 10 或 11 電腦，登入微信 4.x，建議先用小號試聊。微信和鯨鯨用相同權限開啟。安裝路徑儘量只用英文和數字，例如 `D:\WhaleGirl`。

1. 開啟 [Releases](https://github.com/Banan1cee/whale_girl/releases/latest)，下載並執行 `whale-girl-<版本>-setup.exe`。首次安裝選完整包。
2. 按兩下桌面上的「鯨鯨」，在「設定」裡選擇模型，按需填寫 API Key。
3. 開啟「微信橋接」，選中剛登入的微信帳號，點選「啟動」。
4. 在「狀態」裡確認核心和橋接都已執行。換另一個微信號給它發一句「在嗎？」。
5. 收到回覆後，到「人設 → 新增主人」選中剛才的私聊。可以繫結多位主人。

支援 DeepSeek、智譜 GLM、矽基流動、通義千問、豆包、OpenCode 和相容 OpenAI 的服務。也可以接入 Ollama 等本地服務，無需鑑權時可留空金鑰。

> **從舊版升級**　如果還在用 4.6.3 或更早版本，請點選「檢查更新」。沒有提示時先備份 `data/` 和 `config.json`，退出鯨鯨後用[主儲存庫完整包](https://github.com/Banan1cee/whale_girl/releases/latest)覆蓋安裝到原目錄。

## 鯨鯨會做什麼？

<img align="right" src="images/readme/cheer.webp" width="136" alt="鯨鯨歡呼「太棒了！」">

**群組對話範例**

> **你**　@鯨鯨，我面試過了！<br>
> **鯨鯨**　昨天是誰說自己一定沒機會的？今晚的慶功宴，幫我留個位子！

| 功能 | 行為 |
| --- | --- |
| 微信群回覆 | 被 @ 或叫到名字時接話，話題結束後停下來。可以把長回覆拆成幾條短訊息 |
| 記憶 | 儲存主人相關事實，壓縮舊群組聊天，並在識別失敗時避免猜測 |
| 貼圖 | 自動傳送預設關閉。新裝和升級後均預設按含義選圖。內建圖片自帶標註，自己新增的圖可在啟動器中手寫含義或確認後呼叫看圖服務。也可以匯入帶圖意和向量的 ZIP，或從外掛市集安裝貼圖資源包 |
| 朋友圈 | 讀取當前帳號的本地快取，支援手動點贊、評論和複製文案 |
| 日記 | 每天最多生成一篇，儲存到 `data/diary/YYYY/MM-DD.md` |
| 語音 | 把收到的語音轉成文字，可選 BreezeBlue、MiniMax 或矽基流動傳送語音訊息 |
| 聯網搜尋 | 可用模型原生搜尋、DeepSeek、知乎、Bing 或 360，還能查熱榜、讀連結正文 |
| 群管理 | 繫結微信 ID 的主人在私聊驗證口令後，可禁言、解禁或切換模型 |
| 人設、提醒與主動搭話 | 自訂人設和提示詞，按需設定提醒和主動搭話 |
| 診斷 | 提供日誌、帳號檢查、UIA 自檢和更新檢查 |

<details>
<summary><strong>想把自己的貼圖也教給鯨鯨？</strong></summary>

[貼圖製作與分享](表情包制作与分享.md)介紹單圖示註、本地匹配測試、分享格式和更新方式。

1. 啟動核心並開啟貼圖。在啟動器的貼圖頁選擇圖片，補齊每張圖的畫面或含義。手動放進分類資料夾和從啟動器新增的圖片都可以使用。
2. 製作資源包時填寫編號、版本、作者和來源授權。匯出的 ZIP 包含圖片原檔案、當前標註和本地檢索向量。分享前請核對圖片和文字是否適合公開。匯出不會自動投稿。
3. 收到 ZIP 後可在貼圖頁預覽並確認安裝，也可以在「外掛市集 → 貼圖」瀏覽和安裝。每包可放 1 到 200 張圖，每張最多 4 MiB，ZIP 最多 16 MiB。
4. 按含義選圖時，啟用的資源包會與原相簿一起檢索。更新使用相同編號和作者、更高的三段版本號。停用或解除安裝不會刪除個人相簿裡的原圖和手寫標註。

</details>

## 外掛與主題

外掛市集從 [Muzi0336/WG-plugins](https://github.com/Muzi0336/WG-plugins) 獲取目錄和安裝程式。已經下載的相容 ZIP 可以在「外掛市集 → 從本地安裝」匯入。

普通外掛使用 1 至 4 級權限模型。獨立主題不參與外掛分級，可以覆蓋啟動器頁面樣式、導航、控制元件和桌布。安裝或啟用前請確認來源、權限和外掛說明。

使用編碼 AI 製作外掛、主題或貼圖資源包時，可以安裝官方 [whale-plugin-author skill](https://github.com/Muzi0336/WG-plugins/tree/main/scripts/skills/whale-plugin-author)。具體安裝命令和提示詞見 [外掛作者入門](插件作者入门.md)。

## 更新、停止與恢復

- **檢查更新**　在啟動器中點選「檢查更新」。程式會讀取 `release-manifest.json`，下載官方安裝程式，校驗 SHA-256 後覆蓋安裝。`data/` 和 `config.json` 預設保留。
- **正常停止**　點選「停止」，然後關閉啟動器。核心與橋接會一起退出。
- **清理殘留程序**　關閉啟動器後如仍有程序，可執行 `powershell -File scripts\stop-all.ps1`。指令碼會寫入 `data\PAUSED`，阻止服務自動重啟。
- **恢復執行**　重新開啟 `WhaleLauncher.exe` 並點選「啟動」，暫停標記會被清除。

<details>
<summary><strong>安裝程式裡有什麼？如何使用手機控制檯？</strong></summary>

安裝程式自帶 Node.js 執行時、Python 3.12、`wechatauto` 和 Flutter 執行階段元件。語音傳送使用包內的 Python/WinRT 鏈路，不依賴 .NET 桌面執行時，也不需要額外執行 `npm install`。

升級時可以直接再次執行安裝程式。嚮導會沿用原安裝目錄，也允許更換位置。升級或遷移前請備份 `data/` 和 `config.json`。更換安裝目錄後，需要自行遷移配置與資料。`WhaleLauncher.exe`、同級 DLL 和 `launcher_runtime/` 必須一起保留。

手機遠端控制檯使用獨立埠，安裝與配對步驟見 [遠端控制說明](../tools/remote-console/README.md)。手機和電腦需加入同一個 Tailscale 網路。使用手機控制時，以普通 Windows 權限開啟微信和鯨鯨。Windows 桌面自管核心預設使用[命名管道](架构总览.md#本地连接)。

</details>

## 配置

<img align="right" src="images/readme/settings.webp" width="120" alt="鯨鯨眨著眼調整滑桿">

啟動器寫入 `data/settings.json` 的值優先於 `config.json`。微信管理命令需要先在「設定 → 管理員魔咒」儲存口令，再由繫結微信 ID 的主人在私聊驗證。不需要 Windows 管理員權限。

大部分配置可在啟動器「設定」頁完成。高階使用者也可以直接編輯 `config.json`。配置模板見 [config/config.example.json](../config/config.example.json)，本地 `config.json` 已被 `.gitignore` 忽略。

| 欄位 | 用途 |
| --- | --- |
| `provider` / `deepseek.apiKey` | 模型服務商與 API Key |
| `persona.master.names` / `persona.master.wxids` | 主人名稱與微信內部 ID（WXID） |
| `gateway.wechat.inboundToken` | 微信橋接令牌，建議修改預設值 |
| `group.requireAt` | 群組聊天中是否必須先 @ 才會觸發 |
| `chat.privateMaxChars` | 私聊回覆長度上限 |
| `diary.enabled` / `diary.time` | 自動日記開關與生成時間 |

完整欄位、預設值和主人/管理員規則見 [設定說明](设置说明.md)。

## Linux 與 Docker（試用）

Linux 程式碼基線提供統一 Runtime Supervisor、CLI、Flutter/Web 控制入口、Xvfb、systemd 和 headless/browser Docker。正式 Linux 支援仍以 Ubuntu 24.04 實機認證記錄為準，詳見 [Linux 部署與驗收](linux-deployment.md)。

準備好支援 Linux 容器的 Docker 和 Compose 外掛，下載並解壓包含 `compose.yaml` 的原始碼。**首次建議使用視覺化版**，可在同一網頁裡掃碼、管理和操作微信。已使用舊版 Compose 的使用者請先看[保留原資料的步驟](linux-deployment.md#docker-upgrade)。

- Windows 開啟 Docker Desktop，按兩下根目錄的 `docker-start.cmd`。
- Linux 在原始碼根目錄執行 `sh docker-start.sh`。

等控制檯就緒後，按 `Y` 生成配對金鑰，開啟終端顯示的地址（預設 `http://127.0.0.1:8788/`），貼上 `pairingKey` 的值。首次構建會聯網下載依賴和微信，無需手填安裝程式地址或校驗值。僅支援 `linux/amd64`，遠端連線、切換輕量版和常見報錯見 [Docker 安裝說明](linux-deployment.md#5-docker)。

## 文件

| 文件 | 內容 |
| --- | --- |
| [設定說明](设置说明.md) | 全部配置項和管理員命令 |
| [人設打包與分享](人设打包与分享.md) | 人設、提示詞設定與純資料打包分享 |
| [接入微信](接入微信.md) | 微信橋接、UIA 提權與多帳號說明 |
| [日記功能](日记功能.md) | 日記行為和故障排查 |
| [朋友圈實現](朋友圈实现.md) | 朋友圈快取、讀取與手動互動 |
| [搜尋模組](搜索模块.md) | 搜尋來源與相關性規則 |
| [維護手冊](维护手册.md) | 日誌、備份、自救和恢復出廠 |
| [架構總覽](架构总览.md) | 核心、橋接、啟動器與資料流 |
| [Linux 部署與驗收](linux-deployment.md) | Profile、CLI、systemd、Docker、備份、遷移和認證門禁 |
| [打包與簽名](打包与签名.md) | 構建、打包、簽名和發版步驟 |
| [外掛作者入門](插件作者入门.md) | 下載官方外掛作者 skill |
| [外掛市集規範](插件市场规范.md) | 安裝、授權、來源校驗與風險 |
| [外掛安全檢測](插件安全检测.md) | 市場檢查與溯源能夠證明什麼 |
| [外掛下載指南](插件下载指南.md) | 安裝、更新、啟用與解除安裝外掛 |
| [更新記錄](CHANGELOG.md) | Windows 主線完整版本變更（含 4.4 Flutter 與 4.5 貼圖） |
| [Linux 更新記錄](linux/CHANGELOG.md) | Linux 獨立版本線 |
| [Docker 更新記錄](docker/CHANGELOG.md) | Docker 獨立版本線 |

## 開發

<img align="right" src="images/readme/coding.webp" width="118" alt="鯨鯨戴著圓眼鏡寫程式">

開發、測試、打包和發版步驟見 [CONTRIBUTING.md](../CONTRIBUTING.md)。

```powershell
npm test
npm run ci
```

核心使用 CommonJS，執行時沒有 npm 依賴。逐項覆蓋說明見 [迴歸測試覆蓋對照](回归测试覆盖对照.md)。

<details>
<summary><strong>專案結構與本地資料位置</strong></summary>

```text
whale-girl/
├─ server.js                 # HTTP 服務與 webhook
├─ WhaleLauncher.exe         # 圖形入口
├─ src/                      # Node.js 核心
├─ bridge/                   # Windows 微信橋接
├─ bridge_linux/             # Linux 橋接原始碼
├─ linux/                    # Linux Supervisor、CLI、systemd 與釋出門禁
├─ installer/linux/          # 原生伺服器、Docker 和 Selkies 部署
├─ launcher_flutter/         # Flutter 啟動器原始碼
├─ launcher/                 # WPF 歷史參考實現
├─ installer/                # Windows 安裝器
├─ config/                   # 配置模板
├─ assets/                   # 人設預設與詞庫
├─ scripts/                  # 構建與維護指令碼
├─ docs/                     # 專案文件。Linux 與 Docker 更新記錄獨立存放
├─ website/                  # 靜態官網
├─ vendor/                   # 固定版 wechatauto
└─ tests/                    # 自動化測試
```

執行時生成的檔案留在本地，包括`data/`（金鑰、記憶與日誌）、`runtime/`（隨包執行時）、`artifacts/`（構建產物）和 `config.json`（本地配置）。

</details>

## 安全與隱私

<img align="right" src="images/readme/privacy.webp" width="132" alt="鯨鯨抱著小鎖，示意保密">

使用雲模型時，生成回覆所需的對話上下文會傳送給你配置的模型服務商。

- 獨立 HTTP 核心預設只監聽 `127.0.0.1:8787`，沒有公網登入層，不要暴露到網際網路。
- 不要提交 API Key、微信號、群號、聊天記錄或其他個人資料。
- 微信橋接依賴 UI 自動化和本地微信資料庫讀取。它不會修改微信客戶端或注入程式碼，但仍可能違反微信使用條款，帳號風險由使用者承擔。
- 回覆由大模型生成。公開群應謹慎啟用自動回覆。
- 第三方外掛可能造成隱私洩露、資料損壞、異常發言、帳號風險或第三方費用。市場收錄與檢測不構成安全擔保，詳見[外掛免責宣告](插件免责声明.md)。
- 隱私政策見 [PRIVACY.md](PRIVACY.md)。

## 下載與簽名

只從 [GitHub Releases](https://github.com/Banan1cee/whale_girl/releases) 下載安裝程式。請核對 Release 中的版本、附件和 `SHA256SUMS.txt`，校驗命令見 [DOWNLOAD.md](DOWNLOAD.md)。

當前公開發行包尚未完成生產簽名，Windows 可能顯示「未知釋出者」。簽名規則見 [CODE_SIGNING_POLICY.md](CODE_SIGNING_POLICY.md)。

## 致謝

- 鯨鯨圖示的原型由 **上善无形** 創作。本專案圖示是在其原創角色基礎上的二創作品，詳見 [NOTICE.md](NOTICE.md)。
- **[wechatauto-replica](https://github.com/fanyuantaier/wechatauto-replica)**（Apache-2.0）是 Windows 微信 4.x 自動化庫。固定副本位於 `vendor/wechatauto/`。
- **[wxauto](https://github.com/cluic/wxauto)**（Apache-2.0）是 Windows 微信自動化專案，為 `wechatauto-replica` 提供了思路與介面基礎。
- **[VB-CABLE](https://vb-audio.com/Cable/)** 是可選的語音傳送虛擬音效卡。安裝程式只附帶官方安裝程式。

## 許可證

本專案使用 **AGPL-3.0-only**，見 [LICENSE](../LICENSE)。允許商業使用。分發修改版或透過網路提供服務時，必須按 AGPL-3.0 提供完整對應原始碼，並保留 [NOTICE.md](NOTICE.md) 中的署名。

---

<p align="center">
  <img src="images/readme/farewell.webp" width="150" alt="鯨鯨和小鯨魚在浪花裡揮手道別"><br>
  讀到這裡，辛苦啦。下次群組裡見！
</p>
