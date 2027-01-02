# AGENTS.md —— 给 AI / 自动化协作者的项目约定

本文件是进入这个仓库时的默认约定。任务书 / 用户当次指令与这里冲突时，以任务书 / 当次指令为准；
它们没写到的部分，按下面来，不要每次再问。

## 1. UI 改动的默认落点：Flutter 启动器

本项目说「UI / 界面 / 设置项 / 加个开关 / 加个按钮 / 改个文案」，**默认指 `launcher_flutter/` 中的 Flutter 启动器**，Windows 入口仍叫 `WhaleLauncher.exe`。

- 页面在 `launcher_flutter/lib/ui/`，状态与操作编排在 `lib/app/`，进程和平台能力在 `lib/platform/`。
- `launcher/` 的 WPF 源码只保留作历史视觉与行为参考，停止功能维护；不要把新功能默认写到 WPF。
- 内核不提供网页界面，`GET /` 返回 404 JSON；启动器与桥接使用的 `/api/*` 及 CSRF / Origin / 远程 token 安全校验必须保留。
- 手机远程控制台在 `tools/remote-console/`，使用独立回环端口。调整手机设置时核对桌面入口与共用配置接口，不要在内核恢复静态网页服务。

### 启动器验证与构建

在 `launcher_flutter/` 运行 `flutter analyze`、`flutter test`；Windows 发布构建从仓库根目录运行：

```powershell
$launcherVersion = (Get-Content package.json -Raw | ConvertFrom-Json).version
pwsh -NoProfile -File launcher_flutter/scripts/build-windows.ps1 -Version $launcherVersion
```

- Flutter SDK 放入 PATH，或给脚本传 `-Flutter <flutter.bat 的路径>`；Windows 编译还需要 Visual Studio C++ 桌面构建工具、Windows SDK 和可在 PATH 找到的 `nuget.exe`。
- 产物位于 `launcher_flutter/build/windows/x64/runner/Release/`。运行时需要完整目录中的 DLL 和 `launcher_runtime/`，不能只复制 EXE；用户数据保留在 `data/`。
- 未实际构建时明确写「启动器待构建」，未做客户端安装自测时明确说明范围，不把源码检查写成客户端验证通过。
- 安装包由 `.github/workflows/installer.yml` 构建，内置 Node、Python 和 Flutter 运行库；不再安装 .NET 桌面运行时。默认回归验证现行 Node、Python 和 Flutter 实现。WPF 的 C# 回归可通过 `node scripts/test-tasks.js --task <id>` 手动执行。
- 详细步骤见 `CONTRIBUTING.md` 第五节、`launcher_flutter/README.md` 和 `docs/打包与签名.md`。

## 2. 代码与测试

- CommonJS、**零 npm 运行时依赖**、Node ≥ 22；不要引入需要 `npm install` 的运行时依赖。
- 每个行为改动配一条能复现它的测试；修 bug 要「修复前失败、修复后通过」。
- 测试逐文件跑：`node tests/release-notes.test.js`。
  （沙箱里 `node --test "tests/*.test.js"` 可能因 spawn EPERM 失败，这不代表测试坏了。）
- 提交前至少跑：`node scripts/check-layers.js`、`node scripts/release-check.js`、`node scripts/privacy-scan.js .`。
- 中文注释讲「为什么」，不要写「做了什么」式的废话；不重排无关代码。

## 3. 日志与隐私

- 失败日志要能回答「为什么失败」：用 `src/infra/errors.js` 的 `describeError`，
  输出 `type / code / status / detail`；不要只打 `err.message`（`LlmError` 的 message 是给用户看的话术）。
- 日志里不打聊天正文 / 记忆正文，只打长度、计数、结构证据。
- 不提交真实 API Key、wxid、群号、聊天记录、`data/`、日志文件。

## 4. 协作方式

- 每轮修改开始及交付前，先核对 GitHub 最新 main 和待合并 PR，避免覆盖其他协作者更新；本地未提交修改先保留并比较，不直接覆盖。
- 不直接 push `main`：改分支 → PR → CI 绿了再合并。
- 提交信息按 `CONTRIBUTING.md` 第三节（新增 / 改进 / 修复 / 其他 四段），不再另设规范副本。
- 用户可见行为变了，在 `docs/CHANGELOG.md` 补一段，版本规则见第 5 节。

## 5. 版本与 CHANGELOG

- **冻结已发布的记录**。以公开的 Windows 正式 Release 和对应的根目录 `release-manifest.json` 为准。源码版本、候选清单、标签、草稿和测试包都不能证明已发布。两边不一致时先核对正式附件，暂停修改发布归属。
- **只记录事实**。标题使用 `## 版本号`，按版本倒序。开发中的首条不标状态。其余尚未发布的条目在标题下一行写 `> 未发布`。禁止根据下一条标题预测“随某版发布”。
- **用脚本维护状态**。开新版本和回写正式清单时运行 `node scripts/release-notes.js --sync-status`，再运行 `node scripts/release-check.js`。脚本从正式清单取版本，将该条标为 `> 已发布（GitHub Releases）`，把它与上一正式版之间的条目统一标为 `> 未单独发布，随 X 发布`。检查差异，清单和状态一起提交。多次发版未回写时按实际发布时间逐版处理，禁止直接跳过中间正式版。
- 改动属于现有开发版时更新对应分类。新开版本可用 `node scripts/bump-version.js "改动说明"`，按实际内容选择 `--level` 并核对分类。保持 `package.json`、`launcher_flutter/pubspec.yaml` 和首条版本一致，四段热修的末段在 Flutter 用 `+` 连接。
- **Windows/内核主线只维护一份更新记录**：`docs/CHANGELOG.md` 按版本倒序收录全部 Windows 主线版本，
  包括 Flutter 的 `4.4` 和表情包的 `4.5`；不要把 Windows 主线拆成多个版本文件。
  Linux 使用 `docs/linux/CHANGELOG.md`，Docker 使用 `docs/docker/CHANGELOG.md`，
  两者各自维护独立版本，不随根目录 `package.json` 递增，也不混入 4.x 主线更新记录。
- **版本号规范**：
  - 第二位（次版本）只在**增加新功能**时升：`4.0` → `4.1`；没有新功能不许升次版本。
  - 修复与改进只升第三位（补丁）：`4.0.8` → `4.0.9`。
  - 4.x 及以后各主次版本的补丁从 `.0` 连续递增，不能跳过实际使用的补丁号。每个版本都要写清变化，未单独发布的版本也要保留。新功能可按规则开下一次版本，无需虚构补丁凑数。
  - 紧急热修在已发布版本后加第四位：`4.0.8` → `4.0.8.1`，只放紧急修复。
  - 强制更新必须显式指定事故版本，不因四段版本号自动开启。4.1.7 起清单有 `force_versions` 时完整接管强制判定，空名单表示不强制，缺失才兼容 `force` / `force_from` / 时间闸；旧字段仍保留。发布专用策略放 `scripts/release-update-policy.json`，先生成候选资产，安装包可用后才公开。`force_from` 不被 4.1.0 以下历史启动器识别，不能承诺只影响上一版；详情见 `docs/强制更新与熔断.md`。
  - 发现版本号不符合规范时，先提醒开发者和用户，不要发布；`release-check` 会拦截新增功能放错补丁版本的情况。
- **构建测试范围**：只有第二位版本号增加（确实新增了功能）时才做完整构建和安装包测试；
  补丁版本和紧急热修只跑必要回归、发布自检和受影响模块的测试，不做整包构建。
- **main 的必需检查必须每个 PR 都上报**：`protect-main` 要求 `测试 / 分层 / 编译` 和 `构建安装包`
  两个检查都通过才能合并，缺一个就合不了。所以 `installer.yml` 的 PR 触发**不能**加 `paths` 过滤，
  每个 PR 都要启动工作流、让 `构建安装包` 有结论；被 `paths` 挡掉的工作流会让检查永远停在
  「预期检查」，PR 直接卡死（#116 的教训）。
- **补丁也要上报构建检查，但跳过实际打包**：补丁版本的 PR 里，`构建安装包` 以「跳过」
  （skipped）状态上报，跳过算通过，不会真的打安装包；是否真打包仍由 `version-gate` 按版本号判断，
  版本号规则不变。不要为了省时间再给 PR 加路径过滤，也不要把这个检查改成可选。
- **不要补旧账**：发现已发布版本漏写了内容，不要回头补，直接记到下一个补丁版本，并说明是修正遗漏。

## 6. 根目录保持干净

根目录只放 GitHub 识别的文件、项目元数据和 EXE：

- 必须保留：`README.md`、`LICENSE`、`CONTRIBUTING.md`、`.gitignore`、`.gitattributes`、`.github/`、`WhaleLauncher.exe`。
- 兼容性例外，不要移动：`AGENTS.md`（agent 规则入口）、`package.json`（Node/npm 与启动器读版本）、`server.js`（内核入口，老快捷方式也靠它识别安装目录）、`release-manifest.json`（已发布启动器固定从根目录拉更新清单）。
- 其余文档放 `docs/`（`CHANGELOG.md`、`BUGS.md`、`NOTICE.md`、`PRIVACY.md`、`README.en.md` 以及 `linux/`、`docker/` 等独立版本目录），配置模板放 `config/config.example.json`，Python 依赖放 `bridge/requirements.txt`。
- 新增文件先想清楚归属目录，不要再往根目录丢新的 `.md` / `.json` / `.txt` / `.js`。

## 7. 文档、发布说明和弹窗留言

- README 及各语言版介绍产品、安装入口和基本用法。仅在这些事实改变、入口失效或翻译有误时修改。版本信息指向正式发布页和更新记录。不要每次发版改 README、追加功能流水账或写死“当前最新版”。
- 改行为时同步检查相关使用指南、设置和配置示例、隐私说明及开发文档。对照现行实现核对入口、默认值、范围、权限、数据留存、平台限制和失败处理。区分已实现、已实测和已发布，历史记录保留当时语境。检查相对链接和列出的测试命令能否找到对应文件。
- `docs/CHANGELOG.md` 按版本记录实际变化。三级标题用「新增 / 改进 / 修复 / 其他」，每条写清影响与必要操作。仅供追溯的技术细节归入「开发记录」，其内细分使用四级标题。同一事实在同一次发布中只写一次，功能后续有调整时检查汇总结果，避免保留冲突的操作说明。
- `### 更新弹窗留言` 可选，放在本版分类前。可写一句话或多行自定义文案，无需列点。保留维护者原话和语气，未经要求不要代写私人留言、改成摘要或从旧版复制。没有留言时只显示本版可更新提示。兼容旧 `### 更新弹窗摘要`，两种格式只能选一种。不得将技术细节或其他版本留言填入弹窗。
- **禁止精简 CHANGELOG**。润色时保留原有条目、分类、版本归属、技术细节和使用限制，不为缩短发布页而删减、合并或转移条目。启动器的「详细更新」使用完整的 `release_details`。精简只用于发布页。
- **每次 Windows 发布都要优化发布文案**。`scripts/release-copy/` 只保留一份 Markdown，当前为 `windows-v4.10.0.md`。下次发布用 `git mv` 在原目录重命名，只替换文件名中的版本号，再按本版变化改写内容。禁止复制、另建或累积各版文档。历史文案从对应 Git 标签查看。
- 发布文案先写用户能体验的新功能，合并同类说明，按模块整理修复，明确必要操作与兼容性限制。优先介绍启动器内更新，不把完整包误写成只能手动安装。安装说明由脚本按实际附件生成。
- **每次发布都要更新发布页顶部图片**。按本版主题和版本号重新制作横幅，同步核对 `scripts/platform-releases.js` 中的标签、图片路径、替代文字和官网链接。保留历史标签的图片引用，检查桌面和手机缩略效果，不能沿用旧版横幅。
- 发布前分别运行 `node scripts/release-notes.js <版本> --summary`、`node scripts/release-notes.js <版本>` 和 `node scripts/release-notes.js <版本> --github`，核对弹窗原文、完整详情和发布页。检查跨版本遗漏、重复、已撤回功能及兼容性限制，确认发布页已采用本版文案和新横幅。GitHub Release 使用打包生成的 `release-body.md`。正式发布及清单回写按 [打包与签名](docs/打包与签名.md) 操作。

## 8. WeChatauto 源码保护

禁止直接修改 `vendor/wechatauto/` 中的上游源码。兼容修复放在 `bridge/` 或构建脚本中。
允许按上游原样整包升级，并同步更新 `vendor/MANIFEST.sha256` 和版本断言 / 测试。
