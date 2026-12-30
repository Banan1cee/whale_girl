# 参与贡献

欢迎提 PR。这个项目有两条硬规矩：

1. **每个 bug 修复都要配一条能复现它的测试**，修复前失败、修复后通过。
2. **提交信息按第三节的四段格式写**（新增 / 改进 / 修复 / 其他），全仓库只此一份。

## 一、本地跑起来

```bash
# 需要 Node.js 22+（发布使用 24.24.0）（只跑内核 / 单元测试就够）
node -v
npm start            # 只启动内核 HTTP API（127.0.0.1:8787）；界面请用 WhaleLauncher.exe

# 接微信才需要 Python 3.12
python -m pip install -r bridge/requirements.txt
# wechatauto 由仓库 vendor/wechatauto 提供，pip 不需要装它；源码直跑桥接时把 vendor 加进 PYTHONPATH
```

不想装环境：下载 Releases 里的 Windows 安装包并安装，包内带好 Node、Python 和 Flutter 运行库，通过桌面快捷方式启动。

## 二、改代码之前

1. 先看 `docs/BUGS.md`：每个 bug 的现象 / 根因 / 修复 / 回归测试都记在里面，别重复踩
2. 看 `docs/CHANGELOG.md`（Windows 主线）；Linux 和 Docker 分别看 `docs/linux/CHANGELOG.md`、`docs/docker/CHANGELOG.md`：确认你要改的东西没人正在做
3. 按改动范围确认基线：`npm test` 只跑 Node 用例；Python 用例另用 `python -m unittest discover -s tests -p "test_*.py"`。CI 的 Node、Python 和 Flutter 三组回归及具体命令见 `.github/workflows/tests.yml`、`scripts/test-tasks.json`。Flutter 改动还需在 `launcher_flutter/` 运行 `flutter analyze` 和 `flutter test`。

## 三、提交信息格式

这一节是**唯一的提交信息规范**，`AGENTS.md`、PR 模板、其他文档都只引用这里，不再各自复述。

### 3.1 结构

```
<范围>: <一句话说清这次做了什么>

一、新增
1. 功能名
   - 具体改动
   - 具体改动
2. 功能名
   - 具体改动

二、改进
1. 已有功能名：改成了什么样
   - 以前是 A，现在是 B，为什么

三、修复
1. 现象：原来会怎样
   - 根因
   - 现在的结果

四、其他
1. 打包 / 目录 / 文档 / 依赖 / 清理
```

### 3.2 硬性要求

1. **标题一行**，`范围` 可选（`launcher` / `bridge` / `memory` / `sticker` / `installer` / `ci` / `docs`…），
   一句话说清做了什么，不写「更新」「修改」「若干优化」这种空话。
2. 正文四段**顺序固定**：新增 → 改进 → 修复 → 其他。**某段没有内容就整段删掉**，不要留空标题。
3. 每段内的条目**编号**，细则用 `-` 缩进；**一条改动一行**，一条只讲一件事。
4. 不要写散文式的大段说明。需要讲「为什么」时，跟在对应那一条下面一行即可。
5. 同一个改动只归一类，不要既算「改进」又算「修复」；确实两边都沾，按下面的口诀选一类，并在那一行把另一半说清楚。

### 3.3 四个分类怎么分

| 分类 | 判定标准 | 例子 |
| --- | --- | --- |
| **新增** | 以前没有、现在有了：新功能、新模块、新文件、新接口、新页面 | 启动器（WPF 界面）、动作账本模块、`POST /api/stickers/category` 接口 |
| **改进** | 功能本来就有，但**运作方式或呈现形式变了**：行为、判定、显示、默认值、文案、性能 | 模型能看见自己做过的事、表情包可以自定义分类、设置从网页版搬进启动器、提示词措辞调整 |
| **修复** | 功能**本来就该能用，却跑不出结果或结果错**：崩溃、报错、乱码、发不出去、算错、显示错 | UIA 热激活失败、发送中文乱码、启动器打开桥接页崩溃、时间戳差 7 小时 |
| **其他** | 不属于上面三类：打包、安装包、运行环境、目录结构、依赖、文档、清理缓存 | 运行环境移进安装包、安装包瘦身、删除根目录旧结构、安装包排除表调整 |

判断口诀（从上往下，第一个中的就是它）：

1. **以前压根没这个东西** → 新增。
2. **有这东西，但它的行为或长相交了** → 改进。
3. **有这东西，却根本用不了 / 结果不对** → 修复。
4. **跟用户能感知的功能无关**（打包、环境、目录、文档、清理）→ 其他。

几个容易分错的：

- **加了一个配置项、但它改了已有行为** → 改进（配置项本身不算新功能）。
- **一个 bug 修完后功能表现跟以前明显不同** → 修复，在那一行写清「以前 → 现在」。
- **功能没变，只是换了个界面承载** → 改进（呈现形式变了），不是新增。
- **安装包里多了或少了一个文件** → 其他，不是新增/修复。

### 3.4 示例

```
sticker: 自定义分类 + 动作账本

一、新增
1. 动作账本（src/core/events.js）
   - 记录表情包、文字发送、读链接、联网四类外部动作
   - 存在会话 events 字段里，不进聊天记录，每轮回读最近 12 条
2. 表情包分类接口 POST /api/stickers/category
   - 支持 add / rename / remove，分类表存 data/sticker-categories.json

二、改进
1. 表情包可以自己加分类
   - 以前只有傲娇/炸毛/其他三类，现在一分类一文件夹，自己加的自己管
   - 删除分类只移出列表，文件夹和图片保留
2. 模型能知道自己做过什么
   - 以前发完表情包，下一轮模型完全不知道，只能编或装傻
   - 现在提示词里注入【最近做过的事】，按回执说话

三、修复
1. 微信 4.2 发出去的中文是乱码
   - 根因：4.2 的 WM_CHAR 收 UTF-16 码元，代码还在按 4.1 的 GBK 字节发
   - 现在按 Weixin.dll 版本自动选编码，数据库回读正常

四、其他
1. 安装包
   - 运行环境移进安装包，排除表补齐（安装包在 CI 构建，体积见运行摘要）
   - 不再打包 tests/、data/
```

## 四、提 PR 的步骤

```bash
# 1. fork 到自己账号，然后
git clone https://github.com/<你的用户名>/whale_girl.git
cd whale_girl
git checkout -b fix/一句话说明

# 2. 改代码 + 补测试
npm test

# 3. 提交（信息格式见第三节）
git add -A
git commit
git push origin fix/一句话说明
```

然后在 GitHub 上点 **Compare & pull request**，按模板填。

`main` 有分支保护（规则集 `protect-main`）：

- 必需检查是 `测试 / 分层 / 编译` 和 `构建安装包`，两个都要有结论才能合并；
- `构建安装包` 在每个 PR 都会上报，但只有次版本号增加时才真的打包，补丁 PR 显示「跳过」，属正常；
- 分支必须与 `main` 保持最新，落后就点 **Update branch**。

合并方式和 review 人数以仓库 Settings → Rules 里的 `protect-main` 为准，这里不重复。

## 五、启动器 / 安装包

### UI 改动与本地验证

「界面 / UI / 设置项 / 加个开关」默认改 `launcher_flutter/`，Windows 入口仍叫 `WhaleLauncher.exe`。`launcher/` 的 WPF 源码停止功能维护，仅作历史参考；默认回归覆盖 Flutter、Node 与 Python。需要复查 WPF 历史行为时，在 `scripts/test-tasks.json` 查找 `manual: true` 的项目并用 `node scripts/test-tasks.js --task <id>` 单独执行。

内核 `GET /` 返回 404 JSON。手机远程控制台位于 `tools/remote-console/`，用独立回环端口读取桌面配置。新增或调整手机设置时，核对桌面入口和共用配置接口。

在 `launcher_flutter/` 执行 `flutter analyze`、`flutter test`。Windows 发布构建从仓库根目录执行：

```powershell
$launcherVersion = (Get-Content package.json -Raw | ConvertFrom-Json).version
pwsh -NoProfile -File launcher_flutter/scripts/build-windows.ps1 -Version $launcherVersion
```

Flutter SDK 需在 PATH 中，也可传 `-Flutter <flutter.bat 的路径>`。产物目录是 `launcher_flutter/build/windows/x64/runner/Release/`；分发或运行时保留 EXE、同级 DLL 和 `launcher_runtime/`，不要只复制 EXE。编译依赖和更多命令见 [Flutter 启动器说明](launcher_flutter/README.md)。

### 安装包与发版

- 安装包只在 GitHub Actions 的 `.github/workflows/installer.yml` 构建，本机不跑 ISCC，也不提交安装包。
- 工作流接受手动 `workflow_dispatch`、`main` 推送、合向 `main` 的 PR 和 `windows-v*` 标签；版本门禁决定分支 / PR 是否实际打包，PR 不上传安装包产物。
- 标签构建生成待核验的 Release 资产包，由维护者确认后发布，不自动创建公开 Release。
- 改了安装脚本、打包排除表或工作流，至少验证一次 installer 流水线与烟测；仅改文档时不据此宣称安装测试通过。
- 详细流程见 [打包与签名](docs/打包与签名.md)。

## 六、PR 检查清单

- [ ] `npm test` 全绿（不许删别人的测试来让它变绿；不要加 `--test-isolation=none`，
      上游测试会用 `t.mock.method` 替换 `https.get` / `websearch`，单进程并发会互相污染）
- [ ] 涉及桥接 / UIA 的改动，Python 用例也跑过
- [ ] 提交信息按第三节的四段格式写，每条改动归到正确的类
- [ ] 新增 / 修改的行为有对应测试，且**修复前会失败、修复后通过**
- [ ] 提交前跑过 `node scripts/check-layers.js`、`node scripts/release-check.js`、`node scripts/privacy-scan.js .`
- [ ] 用户可见改动按版本写进 [Windows 更新记录](docs/CHANGELOG.md)，Linux / Docker 分别写入各自的更新记录。分类内容会合并成发布说明，技术细节可放进「开发记录」。弹窗可单独留言，保留维护者原文。
- [ ] 开发版首条不标状态，中间版本先标 `> 未发布`。升版或回写正式清单后运行 `node scripts/release-notes.js --sync-status`，核对[发布预览](docs/打包与签名.md)并重新运行发布自检。
- [ ] 按实际改动更新操作指南、配置示例、权限和隐私说明，运行 `node tests/documentation.test.js` 检查链接与测试路径。README 及翻译只维护长期介绍和入口，日常发版无需修改。
- [ ] 修的是 bug 就在 `docs/BUGS.md` 加一行：现象 / 根因 / 修复 / 版本 / 回归测试
- [ ] `git status` 里没有 `data/`、`config.json`、`wechatauto_db/`、日志、缓存、安装包产物
- [ ] 没有提交任何真实 Key 或 wxid
- [ ] 中文注释清楚说明「为什么」，不是「做了什么」

## 七、提 issue

用仓库里的 issue 模板。bug 请附：

- 现象（最好带日志里的关键几行，把 wxid 和昵称打码）
- 复现步骤
- 版本号（`/api/status` 里的 version）
- 你的环境：微信版本、Windows 版本、有没有装 Python

## 八、不要做的事

- 不要提交任何真实 API Key（提交了就撤回 + 立刻去平台重置 Key）
- 不要提交聊天记录、微信号、截图里的真实昵称
- 不要为了「能跑」去改测试断言或跳过测试
- 不要引入需要 `npm install` 的运行时依赖（这个项目刻意保持零依赖）
- 不要直接 push `main`：改分支 → PR → CI 绿了再合并
