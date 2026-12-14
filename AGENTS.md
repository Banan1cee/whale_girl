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
- 安装包由 `.github/workflows/installer.yml` 构建，内置 Node、Python 和 Flutter 运行库；不再安装 .NET 桌面运行时。现有 WPF 回归仍由 `tests.yml` 保留。
- 详细步骤见 `CONTRIBUTING.md` 第五节、`launcher_flutter/README.md` 和 `docs/打包与签名.md`。

## 2. 代码与测试

- CommonJS、**零 npm 运行时依赖**、Node ≥ 18；不要引入需要 `npm install` 的运行时依赖。
- 每个行为改动配一条能复现它的测试；修 bug 要「修复前失败、修复后通过」。
- 测试逐文件跑：`node tests/xxx.test.js`。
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
- 用户可见行为变了，在当前主版本线的 `docs/<主版本.次版本>/CHANGELOG.md` 补一段，版本规则见第 5 节。

## 5. 版本与 CHANGELOG

- **已发布版本冻结**：GitHub Releases 上已经发过的版本，不再往它的条目里加内容。
- **所有版本都要标发布状态**，在版本标题下面单独一行，不要写在标题行：
  - 已发布：`> 已发布（GitHub Releases）`
  - 两个发布之间、没有单独发版的中间版本：`> 未单独发布，随 X 发布`，X 是它跟随的下一个已发布版本
    （例：`4.0.2`～`4.0.4` 标 `随 4.0.5 发布`）。
  - 正在开发的最新版本**不标发布状态**，等它确定发布或已经有下一个版本时再补。
- 标记只能写在 `## 4.0.8` 这种纯版本标题的下一行，`release-check` 和 `release-notes` 依赖标题格式；
  `release-notes` 会自动剔除状态行，不会带进 GitHub Release 或更新弹窗。
- **新改动进下一个补丁版本**：已发布版本是 `4.0.8`，新的修复 / 改进就写进 `4.0.9`；
  已发布 `4.0.9` 就写进 `4.0.10`。记录放在 `docs/<主版本.次版本>/CHANGELOG.md`，
  例如 `4.4.x` 在 `docs/4.4/CHANGELOG.md`、`4.5.x` 在 `docs/4.5/CHANGELOG.md`；
  新的次版本建立新目录。同时把 `package.json` 的 `version` 改成同一个版本，
  保证 `release-check` 的「package.json 版本 = CHANGELOG 最新条目」通过。
- **Windows/内核主线与平台独立版本分开**：`docs/CHANGELOG.md` 是总索引和 4.3 及更早历史；
  Linux 使用 `docs/linux/CHANGELOG.md`，Docker 使用 `docs/docker/CHANGELOG.md`，
  两者各自维护独立版本，不随根目录 `package.json` 递增，也不混入 4.x 主线更新记录。
  Flutter 启动器属于 `4.4` 主线，表情包属于 `4.5` 主线。
- **版本号规范**：
  - 第二位（次版本）只在**增加新功能**时升：`4.0` → `4.1`；没有新功能不许升次版本。
  - 修复与改进只升第三位（补丁）：`4.0.8` → `4.0.9`。
  - **补丁号禁止跳号，所有 4.x 及以后的主线都要从 `.0` 连续递增**：`4.2.1` 之后必须先有
    `4.2.2`、`4.2.3`，才能升到 `4.3.0`；不许为了省事直接跳到大版本。中间版本即使不单独发布，
    也要在 CHANGELOG 里占一行并标 `> 未单独发布，随 X 发布`，写清这一版改了什么。
    `release-check` 的「版本号连续（不跳号）」现在逐条 4.x 主线校验，缺一个就红。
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
- 其余文档放 `docs/`（`CHANGELOG.md`、`BUGS.md`、`NOTICE.md`、`PRIVACY.md`、`README.en.md` 以及 `4.4/`、`4.5/`、`linux/`、`docker/` 等版本目录），配置模板放 `config/config.example.json`，Python 依赖放 `bridge/requirements.txt`。
- 新增文件先想清楚归属目录，不要再往根目录丢新的 `.md` / `.json` / `.txt` / `.js`。

## 7. Release 更新报告与用户摘要

- **`### 更新弹窗摘要` 必须是版本标题下的第一节**：写在 `## 4.1.0` 下一行之后、所有修复/改进小节之前；`scripts/release-notes.js` 按这个标题提取弹窗摘要，不要把它埋到版本末尾。
- **GitHub Release 正文是写给开发者的**：可以详细，但必须分类，保留「修复 / 改进 / 新增 / 其他」等小标题；同类条目合并，按用户影响或重要性排序，不堆无关噪音。
- **启动器更新弹窗是写给普通用户的**：只保留最重要的变化，最多 5 行，每行 `- ` 开头、不超过 15 个汉字（含标点），不写文件名、模块名、提交号、实现细节和排查过程。
- 详细内容留在当前版本目录 `CHANGELOG.md` 摘要之后的正文和 GitHub Release 正文；弹窗摘要只做索引，让用户快速知道“这版对我有什么影响”。
- 示例（启动器弹窗）：
  ```
  修复启动器残留
  同一账号多窗口
  恢复朋友圈日记
  官网域名已更新
  ```

## 8. WeChatauto 源码保护

禁止直接修改 `vendor/wechatauto/` 中的上游源码。兼容修复放在 `bridge/` 或构建脚本中。
允许按上游原样整包升级，并同步更新 `vendor/MANIFEST.sha256` 和版本断言 / 测试。
