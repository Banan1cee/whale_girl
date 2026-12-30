<p align="center"><a href="../README.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a> · <strong>日本語</strong> · <a href="README.en.md">English</a> · <a href="README.ko.md">한국어</a></p>

<p align="center">
  <img src="images/readme/welcome-ja.webp" alt="READMEへようこそ！" width="430">
</p>

<h1 align="center">Whale Girl · 鲸鲸</h1>

<p align="center">PC で動く WeChat の AI パートナー。おしゃべりも、思い出話も、スタンプ選びも得意です。</p>

<p align="center">
  <a href="https://github.com/Banan1cee/whale_girl/releases/latest"><img src="https://img.shields.io/github/v/release/Banan1cee/whale_girl" alt="GitHub Release"></a>
  <a href="https://github.com/Banan1cee/whale_girl/actions/workflows/tests.yml"><img src="https://github.com/Banan1cee/whale_girl/actions/workflows/tests.yml/badge.svg?branch=main" alt="CI"></a>
  <a href="https://github.com/Banan1cee/whale_girl/stargazers"><img src="https://img.shields.io/github/stars/Banan1cee/whale_girl?style=flat-square&amp;label=Stars" alt="GitHub Stars"></a>
  <a href="../LICENSE"><img src="https://img.shields.io/badge/License-AGPL%20v3-blue.svg" alt="AGPL-3.0-only"></a>
</p>

<p align="center"><a href="https://github.com/Banan1cee/whale_girl/releases/latest"><strong>Windows 版を入手</strong></a> · <a href="https://wgirl.zyyc.cc/">公式サイト</a> · <a href="接入微信.md">設定ガイド</a> · <a href="https://github.com/Banan1cee/whale_girl/issues">不具合の報告</a></p>

## 鯨鯨が帰ってきました

<img align="right" width="166" src="images/readme/thanks.webp" alt="いつもそばにいてくれてありがとう">

リポジトリにアクセスできなくなったとき、正直、不安でした。引っ越し先まで何人がたどり着けるだろう。この先も一緒に、この小さなクジラの世話をしてくれる人がいるだろうか、と。

とくにお礼を言いたいのは、不具合に遭っても、もう一度報告に来てくださった皆さんです。直ったと思ったら、パッチを何度も試してくれて、「最初の一通は送れました。でも時間を置くとまた止まります」と、スクリーンショットやログを届けてくれました。初めての人にインストーラーを探してあげたり、設定に付き合ったり、仮のリポジトリまで来てコードを書き、PR を送ってくれた人もいました。

小さなクジラを育てに来たはずが、いつの間にか一緒に直すところまで手伝ってくれましたね。ずっとそばにいてくれて、本当にありがとう。

やっと鯨鯨を連れて帰れました。この場所をまた開けたこと、そして何より、ここで皆さんにまた会えたことがうれしいです。

— Banan1cee

> **メインリポジトリが復旧しました。** 仮のリポジトリでの最終リリースは [4.6.3.1](https://github.com/whalegirl12/whale_girl/releases/tag/windows-v4.6.3.1) です。今後の更新、不具合の報告、プルリクエストは [Banan1cee/whale_girl](https://github.com/Banan1cee/whale_girl) で受け付けます。

## はじめに

Windows 10 または 11 で [対応するバージョンの WeChat](接入微信.md) にログインします。最初はサブアカウントがおすすめです。WeChat と Whale Girl は同じ権限で起動し、インストール先には `D:\WhaleGirl` などの英数字のパスを選んでください。

1. [リリースページ](https://github.com/Banan1cee/whale_girl/releases/latest)で初回用のフルインストーラー `whale-girl-<バージョン>-setup.exe` をダウンロードし、実行します。
2. デスクトップの「鲸鲸」を開き、「设置」でモデルを選びます。必要に応じて API キーを入力してください。
3. 「微信桥接」でログイン済みのアカウントを選び、「启动」を押します。
4. 「状态」でコアとブリッジが起動したことを確認し、別のアカウントから「こんにちは」と送ってみましょう。
5. 返信が届いたら「人设 → 添加主人」でその相手を選びます。オーナーは複数登録できます。

DeepSeek、GLM、SiliconFlow、Qwen、Doubao、OpenCode、OpenAI 互換 API に対応しています。Ollama などのローカル環境で認証が不要なら、キーは空欄で構いません。

> **旧バージョンからの更新**　4.6.3 以前では「检查更新」を押してください。更新が表示されない場合は `data/` と `config.json` をバックアップし、アプリを終了してから[フル版](https://github.com/Banan1cee/whale_girl/releases/latest)を同じ場所に上書きインストールします。

## 鯨鯨にできること

<img align="right" src="images/readme/cheer.webp" width="136" alt="大喜びの鯨鯨">

**グループでの会話例**

> **あなた**　@鯨鯨 面接に受かったよ！<br>
> **鯨鯨**　昨日、絶対ダメだって言ってたのは誰だっけ？ お祝いの席、私の分も空けてね！

| 機能 | 内容 |
| --- | --- |
| グループチャット | メンションや名前に反応し、話の流れに合わせて短く返信します。話題が終わると静かになります。 |
| 記憶 | オーナーが個別チャットで話したことを覚え、古いグループ会話は要約します。読めない画像については推測を避けます。 |
| スタンプ | 自動送信は初期設定でオフです。画像の説明をもとに、話題に合う一枚を選びます。 |
| モーメンツ | 選択中のアカウントのローカルキャッシュを読み、手動でいいね、コメント、文章のコピーができます。 |
| 日記 | 1 日 1 件まで、`data/diary/YYYY/MM-DD.md` に保存します。 |
| 音声 | 受信した音声を文字に起こします。BreezeBlue、MiniMax、SiliconFlow で音声返信もできます。 |
| 検索 | モデル内蔵の検索、DeepSeek、知乎、Bing、360 に対応し、トレンドやリンク先の本文も参照できます。 |
| 管理 | 登録済みのオーナーは個別チャットで合言葉を確認してからミュート、解除、モデル切り替えができます。 |
| キャラクター | 性格、話し方、リマインダー、自発的な声かけを設定できます。 |
| 診断 | ログ、アカウント、UI Automation、アップデートを確認できます。 |

<details>
<summary><strong>自分のスタンプを使うには</strong></summary>

1. コアを起動し、「表情包」を有効にします。画像を追加するか分類フォルダーに置き、説明を手入力します。同意のうえで画像認識サービスを使うこともできます。
2. パックの ID、バージョン、作者、利用許諾を入力します。書き出した ZIP には原画像、説明、検索用ベクトルが入ります。書き出しだけで公開されることはありません。
3. ZIP の中身を確認してインストールするか、「插件市场 → 表情包」から選びます。1 パック 1～200 枚、1 枚 4 MiB、ZIP 全体で 16 MiB までです。
4. 有効なパックと自分の画像を一緒に検索します。更新時は ID と作者を変えず、3 つの数字をドットで区切ったバージョン番号を上げます。削除しても自分の画像と説明は残ります。

[スタンプの作成と共有](表情包制作与分享.md)

</details>

## プラグインとテーマ

[マーケット](https://github.com/Muzi0336/WG-plugins)の一覧から選ぶか、「插件市场 → 从本地安装」で互換 ZIP を読み込みます。設定はインストール済みの各プラグインから開けます。権限は 4 段階です。テーマは別扱いで、ナビゲーションや操作部品、壁紙などを変更できます。導入前に配布元と権限を確認してください。

AI でプラグイン、テーマ、スタンプパックを作るには、開発用 AI ツールに [whale-plugin-author](https://github.com/Muzi0336/WG-plugins/tree/main/scripts/skills/whale-plugin-author) をインストールします。[作者向けガイド](插件作者入门.md)に手順とプロンプト例があります。

## 更新、停止、再開

- 「检查更新」で `release-manifest.json` を読み、公式インストーラーの SHA-256 を確認して上書きします。事前に `data/` と `config.json` をバックアップし、保存場所を変えるときは手動で移してください。
- 「停止」を押してからランチャーを閉じます。プロセスが残った場合はインストール先で `powershell -File scripts\stop-all.ps1` を実行します。`data\PAUSED` が作成され、自動再起動が止まります。
- `WhaleLauncher.exe` を開いて「启动」を押すと、一時停止が解除されます。

<details>
<summary><strong>同梱環境とスマートフォンからの操作</strong></summary>

Windows 版には Node.js、Python 3.12、`wechatauto`、Flutter が含まれます。音声返信は Python/WinRT を使います。.NET デスクトップ環境や `npm install` は不要です。EXE、DLL、`launcher_runtime/` は同じ場所に置いてください。

[スマートフォン用コンソール](../tools/remote-console/README.md)は専用ポートを使います。両端末を同じ Tailscale ネットワークにつなぎ、PC の両アプリを標準ユーザー権限で起動します。ランチャーは管理対象のコアと[名前付きパイプ](架构总览.md#本地连接)で通信します。

</details>

## 設定

<img align="right" src="images/readme/settings.webp" width="120" alt="ウインクしながらスライダーを調整する鯨鯨">

`data/settings.json` が `config.json` より優先されます。「设置 → 管理员魔咒」で合言葉を設定し、登録済みのオーナーが個別チャットで本人確認を行います。Windows の管理者権限は不要です。[設定例](../config/config.example.json)<br clear="right">

| 項目 | 用途 |
| --- | --- |
| `provider` / `deepseek.apiKey` | プロバイダーと API キー |
| `persona.master.names` / `persona.master.wxids` | オーナー名と WeChat 内部 ID（WXID） |
| `gateway.wechat.inboundToken` | ブリッジのトークン。既定値から変更してください |
| `group.requireAt` | グループでメンションを必須にするか |
| `chat.privateMaxChars` | 個別チャットの返信文字数の上限 |
| `diary.enabled` / `diary.time` | 日記の有効化と生成時刻 |

## Linux と Docker（試験提供）

Linux 版にはプロセス監視、CLI、Flutter と Web の操作画面、Xvfb、systemd、2 種類の Docker 構成があります。[Ubuntu 24.04 の実機検証と対応状況](linux-deployment.md)をご覧ください。

Docker と Compose を用意し、`compose.yaml` を含むソースを展開します。対象は `linux/amd64` です。既存環境では先に[データの引き継ぎ](linux-deployment.md#docker-upgrade)を確認してください。初回はブラウザーで QR ログインと WeChat の操作ができる画面付き構成がおすすめです。

- Windows では Docker Desktop を起動し、`docker-start.cmd` をダブルクリックします。
- Linux ではプロジェクト直下で `sh docker-start.sh` を実行します。

初回は依存関係と WeChat がダウンロードされます。`Y` でペアリングキーを発行し、表示された URL（通常は `http://127.0.0.1:8788/`）で `pairingKey` を入力します。[リモート接続と軽量版](linux-deployment.md#5-docker)

## ドキュメント

詳しい手順は中国語のドキュメントでご覧いただけます。

- **使い方**　[設定と管理コマンド](设置说明.md) · [キャラクター設定の共有](人设打包与分享.md) · [WeChat 接続と複数アカウント](接入微信.md) · [日記とトラブル対応](日记功能.md) · [モーメンツ](朋友圈实现.md) · [検索の仕組み](搜索模块.md)
- **運用と開発**　[ログの確認](功能日志.md) · [メモリの管理](记忆系统.md) · [アーキテクチャ](架构总览.md) · [Linux の導入と検証](linux-deployment.md) · [ビルドと署名](打包与签名.md)
- **プラグイン**　[プラグインの作成](插件作者入门.md) · [マーケットの規約](插件市场规范.md) · [プラグインの安全性チェック](插件安全检测.md) · [プラグインの導入](插件下载指南.md)
- **リリース**　[Windows 更新履歴](CHANGELOG.md) · [Linux 更新履歴](linux/CHANGELOG.md) · [Docker 更新履歴](docker/CHANGELOG.md)

## 開発

<img align="right" src="images/readme/coding.webp" width="118" alt="丸眼鏡でコードを書く鯨鯨">

ビルドとリリースの手順は [CONTRIBUTING.md](../CONTRIBUTING.md) にあります。コアは CommonJS で、実行時の npm 依存はありません。`npm test` と `npm run ci` で検証できます。

<details>
<summary><strong>プロジェクト構成とローカルデータ</strong></summary>

```text
whale-girl/
├─ server.js                # HTTP サービスと Webhook
├─ WhaleLauncher.exe        # ランチャー
├─ src/                     # Node.js コア
├─ bridge/                  # Windows 用 WeChat ブリッジ
├─ bridge_linux/            # Linux 用ブリッジ
├─ linux/                   # Linux 監視、CLI、systemd
├─ installer/linux/         # Linux サーバーと Docker
├─ launcher_flutter/        # Flutter ランチャー
├─ launcher/                # 旧 WPF 実装
├─ installer/               # Windows インストーラー
├─ config/                  # 設定テンプレート
├─ assets/                  # キャラクターとスタンプ
├─ scripts/                 # ビルドと保守
├─ docs/                    # ガイドと更新履歴
├─ website/                 # 公式サイト
├─ vendor/                  # 固定版 wechatauto
└─ tests/                   # 自動テスト
```

`data/`、`runtime/`、`artifacts/`、`config.json` はローカルで生成され、リポジトリには含めません。

</details>

## 安全性とプライバシー

<img align="right" src="images/readme/privacy.webp" width="132" alt="南京錠を抱えて口に指を当てる鯨鯨">

- クラウドモデルを使うと、返信に必要な会話の一部が設定先の事業者に送信されます。[プライバシーポリシー](PRIVACY.md)
- 単独の HTTP コアは既定で `127.0.0.1:8787` のみを使います。公開用のログイン機能はありません。インターネットに公開しないでください。
- API キー、WeChat ID、グループ ID、チャット履歴はコミットしないでください。
- ブリッジは UI 自動化とローカルデータベースの読み取りを利用します。クライアントの改変やコード注入は行いませんが、利用規約に抵触したりアカウントが制限されたりする可能性があります。公開グループでの自動返信は慎重に設定してください。
- 第三者製プラグインの掲載や検査は安全性の保証ではありません。情報漏えい、データ破損、誤送信、利用制限、追加費用のリスクがあります。提供元と権限を確認し、バックアップしてから試してください。異常時は無効化し、ID とバージョンを添えて報告してください。[免責事項](插件免责声明.md)

## ダウンロードと署名

[公式リリース](https://github.com/Banan1cee/whale_girl/releases/latest)の添付ファイルと `SHA256SUMS.txt` を確認してください。製品用の署名がまだないため、Windows で「不明な発行元」と表示されることがあります。[検証手順](DOWNLOAD.md) · [署名ポリシー](CODE_SIGNING_POLICY.md)

## 謝辞

- アイコンは上善无形さんのオリジナルキャラクターをもとにした二次創作です。[クレジット](NOTICE.md)
- [wechatauto-replica](https://github.com/fanyuantaier/wechatauto-replica) (Apache-2.0)　Windows の WeChat 4.x 自動化ライブラリ。固定版は `vendor/wechatauto/` にあります。
- [wxauto](https://github.com/cluic/wxauto) (Apache-2.0)　自動化の設計とインターフェースの参考になったプロジェクトです。
- [VB-CABLE](https://vb-audio.com/Cable/)　音声送信で使う仮想オーディオケーブル。公式インストーラーのみ同梱しています。

## ライセンス

[AGPL-3.0-only](../LICENSE) です。商用利用も可能です。変更版を配布する場合やネットワーク経由で提供する場合は、ライセンスに従って対応する完全なソースコードを提供し、[クレジット](NOTICE.md)を保持してください。

---

<p align="center">
  <img src="images/readme/farewell.webp" width="150" alt="波の上で小さなクジラと手を振る鯨鯨"><br>
  最後まで読んでくれてありがとう。またグループチャットでね！
</p>
