# Whale Girl 主题官网

独立静态官网。零第三方运行依赖，使用 Node 脚本在部署时生成多页面，不连接本机程序。版本与插件目录使用真实来源，不手写版本号或编造市场条目。发行记录与插件目录由部署生成，避免浏览器重复分页请求。

## AI 插件创作入口

从插件市场左侧「教程文档 → 用 AI 制作插件」进入教程正文，查看官方 `whale-plugin-author` 安装命令和作者入门链接。正式源为 `Muzi0336/WG-plugins` 仓库的 `scripts/skills/whale-plugin-author`，[作者 Skill](https://github.com/Muzi0336/WG-plugins/blob/main/scripts/skills/whale-plugin-author/SKILL.md)覆盖功能插件、Schema 1 主题与表情资源包（具体以安装后的 `SKILL.md` 版本为准）；官网不复制维护 skill，不在浏览器执行下载安装。入口文案与安装命令以 `scripts/build-website.js` 的 `pluginGuide(data)` 为准，作者入门链接打开站内正文，来源为 `docs/插件作者入门.md`。`author-skill.js` 只增强复制，拒绝剪贴板权限时选中原文并提示手动复制；没有 JavaScript 仍可阅读。入口不计入插件数量或筛选结果。

## 修改指南

正式源码和构建工作流维护在 `Banan1cee/whale_girl`。主站发布到
`https://banan1cee.github.io/whale_girl/`，用户继续访问 `https://wgirl.zyyc.cc/`。
主仓库只打包已生成的公开网页，发布 `site.tar.gz` 和 `site.sha256`。
域名所在的临时仓库定时同步并核对这一份静态文件，失败时保留上次部署。
手动更新时先运行主仓库的 Pages，完成后再运行临时仓库的 Pages。

- `index.html`：首页宣传、更新报告弹窗、最近版本、团队与市场预览。全站共用这里的页头和页脚，生成内页时自动调整相对路径与当前栏目。GitHub 与免费下载始终并排，窄屏省略 Star 数量。
- `pages.css`：所有信息页的桌面优先网格、平板／手机折叠与组件响应状态。
- `polish.css`：全站暗色对比度、信息页共享品牌标识与状态动效令牌；见下方主题和动效规范。
- `guide.css`、`guide.js` 和 `guide-copy.js` 仅用于「教程文档」，负责阅读布局、切换文章、全文搜索和复制当前文章或链接。
- `site.js`：所有页面共用的主题和导航；筛选、目录排序与列表重排渐进增强，无 JavaScript 时信息与链接仍可阅读。
- `site-motion.js`：所有页面共用的卡片入场、菜单、按压反馈、筛选重排、主题切换和折叠动效，支持系统减少动态效果。
- `content/support.json`：支持页文案、链接／二维码渠道、排序、启停、常见问题与非资金贡献方式。新增渠道只改配置和上传图片，不改页面生成脚本。
- `content/contributors.json` 保存两个仓库中已合并 PR 和已关闭 Issue 的作者快照。Pages 构建时用已认证的 GitHub CLI 运行 `node scripts/website-contributors.js`，分页核对总数后按账号汇总，失败时使用随源码提供的快照。同步和渲染时均排除团队成员当前账号和 aliases 中的历史账号，致谢仅显示社区人数、公开用户名和贡献简述。简述按公开 PR 和 Issue 核对后维护在 team.json 的 contributors 中，新增账号暂用贡献数量，避免自动转载未经核对的标题。
- `content/team.json`：首页和团队页按 members 的加入顺序展示，name 用于保留署名，login 对应当前 GitHub 账号。没有寄语时可列出代表性 PR。
- `content/tips.json`：人工核对后的公开打赏记录，禁止放入支付原始导出或未经同意的昵称与留言。
- `style.css`：响应式布局、明暗主题 token、动效；支持系统减少动态效果设置。
- `theme.js`：首屏主题初始化；优先本地选择，否则跟随系统。
- `app.js`：仅首页使用的更新报告弹窗和旧版手机控制入口。
- `whale.svg`：保留的原创矢量素材，打赏区域不加载此图。
- `images/`：网页用图片副本，原图保留在仓库原位置，不要反向覆盖原图。
- `fonts/`：本地 Noto Sans SC（思源黑体体系）400 / 500 / 600 字重及 OFL 许可。字体按当前页面文案和 ASCII 字符子集化；新增中文文案时需重新生成子集，否则新增字会使用系统后备字体。

- `scripts/fetch-website-data.js` 完整分页读取 GitHub Releases，并固定插件市场仓库 `Muzi0336/WG-plugins` 的 `main` 一个 commit，读取 `index-v5.json`（功能插件，条目为 `manifest` + `package` 嵌套结构）与 `index-personas.json`（人设预设）。仅当 `index-v5.json` 返回 404（市场尚未发布该目录）时允许以空功能插件目录继续发布人设；`index-v5.json` 的其他请求失败、格式损坏或 `manifest`/`package` 不完整都会终止部署，不把失败当作空市场发布。
- `scripts/build-website.js` 生成 `downloads/`、每版详情、`plugins/`（功能插件与人设预设目录）、每插件详情、`support/` 与 `team/`，同时生成 sitemap 和 robots。首页版本区沿用 `scripts/render-website-releases.js`。
- 下载历史只包含真实 Release，草稿不可见，预览版明确标注。旧版页面不能链接 `releases/latest`；只展示该版实际存在的资产、大小与 GitHub 提供的 SHA-256（如有）。目录条目中的 ZIP 下载地址固定到本次目录快照 commit。
- 插件市场以当前 Flutter 启动器的统一协议为准，规则见仓库 `docs/插件市场规范.md`、`docs/插件作者入门.md`、`docs/主题.md` 与 `docs/表情包制作与分享.md`。功能插件使用 `whale-plugin/1` 清单，分为 1–4 级：1–3 级在独立子进程中运行受限 Wasm，只能通过 `whale_plugin`（兼容别名 `whale`）的字节接口读写 JSON，没有文件、网络、进程或宿主调用权限；2 级可用于只读 Agent 工具；3 级声明聊天类扩展点或申请读取聊天内容时需单独确认聊天数据访问；4 级 Node 以当前系统用户权限运行，可读写文件、访问网络或启动进程，不是沙箱，清单中的 `calls` 与 `dataAccess` 只约束经宿主 SDK 发起的调用及宿主提供的数据。
- 授权与开关：功能插件、人设包和主题共用「插件、人设与主题」总开关（默认关闭）；表情资源包使用独立的「表情包」总开关。安装只保存文件，不等于授权或启用；启用前需开启对应总开关并按等级逐项确认权限，4 级必须确认「授予完整系统权限」。更新同一插件通常保留设置与数据目录，但需要重新启用并重新确认权限；停用即撤销授权，已产生的外部操作不会因此撤回。
- 主题与资源包：Flutter 启动器支持 Schema 1 主题（`whale-plugin/1` 清单加 `kind: "theme"`，入口为 `theme.json`，通过 `type` 区分纯配色 `light`、局部 HTML `partial` 和完整 HTML `full`；HTML 脚本按声明的权限在宿主原生确认后读写，完整界面仍保留原生窗口与异常恢复入口）和纯数据的表情资源包（`whale-sticker-pack/1`，没有插件等级和代码入口）。按 `docs/主题.md` 的当前限制，正式市场尚未部署本轮 Schema 1 扩展并上架主题，在线安装、在线更新与失败恢复尚未按正式市场流程验收，主题的本地安装、更新与恢复上一版可用。
- 兼容范围：清单 `minAppVersion` 声明最低客户端；未写 `maxAppVersion` 表示在同一契约代次内跟随最新客户端；需要限制时用 `maxAppVersion` 或 `appCompatibility` 按 `appEpoch` 分段（当前 4.x 宿主为契约代次 1），超出清单版本或代次范围后不会被加载或运行。目录条目带 `MaxAppVersion` 时官网卡片和详情页展示兼容区间。清单声明 `AppCompatibility` 时，详情页还会列出各契约代次的范围。功能插件要求的最低版本高于最新正式版时，会在下载前提示仅供开发测试。
- 详情页的作者、兼容范围、权限和许可随正文滚动。人设包提供预览提示，功能插件先展示中文权限说明，展开后可核对清单原名。未知接口直接显示标识。4 级完整系统权限在下载前提示。下载、源码和目录原文使用同一市场快照，版本记录、检测与反馈指向市场仓库。
- 官网抓取范围与审核说明：当前静态插件市场只读取 `index-v5.json` 中的功能插件与 `index-personas.json` 中的人设预设，尚未展示主题或表情资源包目录；`scripts/build-website.js` 的功能插件只接受 `Api: 5`、`Level: 1–4`，人设只接受 `Api: 1`，并拒绝 `Hooks`、`Permissions` 等旧接口字段。页面说明数字签名、摘要校验与模拟测试不构成无毒或实名保证，签名是否对某版本启用及具体检测结果以启动器提示、插件详情与市场 Actions 为准。
- GitHub Pages 使用 `.github/workflows/pages.yml` 自动生成与部署。保留正式发行事件触发、每日刷新和手动触发；插件市场更新最迟在下一次官网刷新同步。首页不展示爱发电昵称。「支持我们」页的「爱发电支持者与打赏公示」默认展示至多两行公开昵称，点击「查看全部名单」原地展开。禁用脚本时默认展示前两位，仍可展开。同步失败时沿用上次成功发布的快照。仅在有经人工核对的逐笔记录时，才在同一区域显示金额、统计和筛选表格。直接打开源码 `index.html` 不等于完整生成后的官网。
- Pages 上传与部署使用包含 run ID 和 attempt 的同一产物名；`scripts/wait-pages-artifact.js` 在上传后最多查询 12 次，确认元数据可见且没有重名后才部署，避免重跑污染。查询失败、过期、重名或等待超时均终止，不删除其他运行的产物。

### 教程文档

- 顶部选择分类，左侧选择文章，右侧「本页目录」定位当前文章的二、三级标题。手机使用侧边抽屉和折叠的本页目录。`Ctrl+K` 或 `⌘K` 打开全文搜索，方向键选择，回车打开，`Esc` 关闭。
- `scripts/website-guide/catalogue.js` 维护分类、文章短名和来源，插件市场侧栏共用其中的插件入门条目。新增文章时选用稳定的短名，保留已公开的短名和小节 ID。快速开始和插件入门由 `scripts/build-website.js` 提供，其他项目文章取自目录中列出的本仓库文档。
- `scripts/website-guide/index.js` 和 `markdown.js` 生成 `guide/index.html`、各篇 `guide/<短名>.html`、本地插图和 `guide/search.json`。文档 HTML 仅支持实际使用的少量格式，其他内容转义。站内教程互链使用相对地址，源码、下载、反馈和第三方服务保留原用途。
- 开启脚本后仅替换正文和相应目录，按需读取同源静态页，并保留浏览历史和位置。第一次使用搜索时才取全文索引，输入的关键词在本地匹配。索引不可用时仍能搜标题。复制 Markdown 取当前文章的可读内容，保留代码、表格和链接。无脚本时直接访问静态页和锚点。
- Android 文档来自 [鲸鲸 Android v0.8.1](https://github.com/Banan1cee/whale_girl_android/tree/464751c50edd4c1c2882cf2057eced2aa984be3e)，遵循上游 AGPL-3.0-only 和 `NOTICE.md`。`scripts/website-guide/android-0.8.1/` 保存该版本根目录的 `README.md`、`CONTRIBUTING.md` 和 `docs/` 下的八篇公开文档。更新时同步替换该目录、版本和来源记录，保留上游署名，核对 Android 安装页和兼容表。
- 执行 `node tests/website-guide.test.js` 检查目录、互链、锚点、搜索与 Markdown，使用下方浏览器验收脚本检查站内切换、手机菜单、搜索、返回与无脚本访问。

### 本地预览

在仓库根目录执行，输出使用独立临时目录或被忽略的 `artifacts/`，不要覆盖 `website/`：

```powershell
node scripts/fetch-website-data.js artifacts/website-data.json
node scripts/build-website.js artifacts/website-data.json artifacts/website-preview
python -m http.server 8099 --directory artifacts/website-preview --bind 127.0.0.1
```

打开 `http://127.0.0.1:8099`。公开 GitHub API 有限流，需要时在环境中设置 `GH_TOKEN`，不要写进文件。只更新官网无需重发启动器 EXE。

本机若出现 `UNABLE_TO_VERIFY_LEAF_SIGNATURE` 且组织证书已安装到系统信任库，可在支持该选项的 Node 上使用 `node --use-system-ca scripts/fetch-website-data.js ...`；不要关闭 TLS 校验。

新文案的字体补集使用 `scripts/subset-website-fonts.py`：在已有 Python/fontTools 的开发环境中，以 Google Fonts 官方 `ofl/notosanssc/NotoSansSC[wght].ttf` 为源字体、生成后的站点为字集来源。保留旧字集，分别输出 400/500/600 字重；字体许可仍为 `fonts/OFL.txt`。该工具不参与客户端运行，也不在 CI 自动下载字体。

真实浏览器验收可使用已安装的 Chrome/Edge，无 npm 测试依赖：

```powershell
node scripts/verify-website.js artifacts/website-preview "C:\Program Files\Google\Chrome\Application\chrome.exe"
```

检查 375 / 768 / 1024 / 1440 / 1920 五种宽度的横向溢出、图片、筛选、分类、排序、菜单、主题、站内导航及返回。1440×900 还会断言首屏实际内容密度、持续动画时间轴推进、暂停后的停帧和偏好保存；逐页审核暗／亮主题所有可见正文和输入占位字的透明叠加对比度；真实模拟快速反向开合、键盘、二维码展开、列表入退场和弹窗暂停恢复。系统减少动态效果和无脚本可读性也单独检查。

截图默认写入被忽略的 `artifacts/website-screenshots/`。`experience-evidence.json` 保存首屏完整卡片数量、列结构和动效验证结果；`contrast-audit.json` 保存逐页面暗／亮主题的文字、输入占位文字数量与检测结果。支持页预览由真实浏览器连续截图生成，`dark-interaction-frames/` 记录暗色模式下的 FAQ 入／退场和快速反向操作，不是手绘效果图。生成预览与截图不等于已经推送或发布。

### 新增、关闭或调整支持渠道

编辑 `website/content/support.json` 的 `channels` 数组。每条渠道独立配置：

| 字段 | 用途 |
| --- | --- |
| `id` | 唯一、稳定的小写英文标识，用于关联打赏公示；有历史记录后不要随意修改或删除 |
| `name`、`description` | 渠道名称与介绍 |
| `type` | `link` 为外部平台，`qrcode` 为本地收款码 |
| `url` | HTTPS 平台链接；二维码类型可不填写 |
| `image` | 二维码类型必填，指向 `images/support/` 中真实存在的 PNG/JPG/WebP 文件 |
| `button`、`instructions` | 按钮与操作说明，操作说明可省略 |
| `enabled` | `true` 显示，`false` 隐藏；关闭渠道不会抹掉历史公示 |
| `order` | 非负整数，数字越小越靠前 |

链接渠道格式示意（请替换为真实公开链接，不要把示例作为新收款渠道上线）：

```json
{
  "id": "another-channel",
  "name": "另一种支持方式",
  "type": "link",
  "url": "https://example.com/support",
  "description": "这条渠道的介绍",
  "button": "前往支持",
  "instructions": "对应的操作说明",
  "enabled": false,
  "order": 20
}
```

二维码渠道把 `type` 改为 `qrcode`，填写 `image: "images/support/your-code.png"` 并上传该图片；按钮会自动变为可展开的二维码入口，不需要修改 HTML 或 JavaScript。二维码图片仅展示实际提供的内容，不自动收集付款信息、不自动确认到账。

页头、介绍、鼓励文案、`faq` 与 `contributions` 同样在该配置中。`contactUrl` 是公示更正的公开联系入口。`defaultChannel` 用于兼容尚未填写渠道标识的旧公示记录，补齐旧记录的 `channel` 前不要改变它。

所有 `website/` 文件都会公开，**关闭显示不等于保密**。配置和图片不放密钥、完整订单号或原始付款凭证。生成器校验类型、重复 ID、HTTPS 链接和二维码路径，非法配置会停止生成。修改配置后仍需正常提交、部署；这是配置驱动的静态官网，不是带账号的管理后台。

### 主题对比度与动态反馈

- `polish.css` 的暗色表面、正文字色、次要文字、强调色和主要按钮文字作为同一组 token 维护。改色时逐页检查真实组合，不能只检查裸色值；表面背景、半透明蒙层和卡片底色都会改变最终对比度。暗／亮主题的普通文字和占位文字验收均至少 4.5:1。
- 可点击元素用 `:hover` / `:focus-visible`、短暂 `:active` 和经过、按下、选中三种不同状态传达反馈。装饰或纯展示卡片不改手型，不做假按钮；表格行高亮但不逐格运动。
- `site-motion.js` 使用共享的动画状态控制器；同一元素同一效果的新状态从当前帧反向或继续，不叠加互相覆盖的 transform。共享流程覆盖状态入／离场、菜单、`details` 展开收起、列表重排、按压释放。
- 浏览器支持 View Transitions 时，站内换页和明暗主题切换使用交叉淡化。站内链接保留浏览器默认导航，不在新页面加载前隐藏当前正文。系统减少动态效果或全站暂停时立即落在明确的开／关状态，不把内容留在半展开、透明或缩放状态。
- 新增品牌标识使用现有启动器图标副本，不另画 Logo、不生成新角色，也不以动画替代真实内容。
- 入／离场和组件状态节奏参考 Claude 官网，使用本项目原生状态控制实现，不复制其品牌素材、插画或打包代码。

### 打赏公示维护

初始收款入口为团队确认的爱发电主页；以后新增方式由 `content/support.json` 管理，页面不再绑定某一家平台。这是**团队创作打赏**，不是限定用途项目经费，不承诺全部用于服务器开销；不公开团队个人支出。官网没有支付后台，也不会自动同步各渠道订单。

`content/tips.json` 初始 `updatedAt: null`、`entries: []` 表示尚未公布记录，**不表示没有收到打赏**。首次公布时设置日期；每次更新均人工核对。每条仅允许以下字段（金额以人民币整数分保存，避免浮点计算误差）：

```json
{
  "updatedAt": "2026-11-13",
  "entries": [
    { "id": "tip-example", "date": "2026-11-12", "amountMinor": 500, "currency": "CNY", "consent": false, "channel": "afdian" }
  ]
}
```

上例仅为格式示意，不是真实打赏，不能作为初始数据上传。`channel` 填支持配置中已登记的 ID，表格会自动显示对应名称并支持筛选；未知渠道会拒绝生成，历史记录可引用已经关闭显示的渠道。匿名记录不写 `name` 和 `message`。仅在获得展示同意后填写 `consent: true`、`name`（公开昵称）、`message`（可选公开留言）。`id` 使用自行生成的公示编号，不用原始订单号。日期不得晚于更新日，ID 不重复。金额口径为渠道记录的人民币打赏金额、未扣手续费；已公示合计不是实时余额。

只提交公开的最小数据。真实姓名、手机号、支付账号、完整订单号、原始付款截图与原始导出表均不得进仓库。更正或匿名请求通过爱发电联系团队后人工处理。生成器拒绝未同意的姓名留言、未知字段、非法日期和非整数金额。

## 规范

### 域名

正式域名是 `wgirl.zyyc.cc`，不要使用 `www.` 前缀。换域名时同步更新以下配置：

1. `website/CNAME`：只写裸域名。
2. `index.html` 的 `<link rel="canonical">`：与 CNAME 完全一致，保留结尾 `/`。
3. `scripts/build-website.js` 的 `ORIGIN`：用于教程、下载页和 sitemap。
4. GitHub 仓库 **Settings → Pages → Custom domain** 与公网 DNS：`wgirl` 的 CNAME 应指向当前实际托管 Pages 的账号。切换域名前先验证目标站点和证书。

`website/CNAME` 会随 Actions 产物一起发布。GitHub Actions 部署的实际域名由 Pages 设置和公网 DNS 决定。

### 内容

- 只写已确认的事实与已发行版本，不虚构功能、数据或用户评价。
- 对话、角色场景均为示意文案，需明确标注。
- 页面全部使用相对路径，保证托管在子路径下也能正常加载。
- 维护 `index.html` 中的 SEO 描述、canonical 与下载链接，避免指向失效资产。

### 资源与许可

- `images/launcher-icon.png` 需与 Flutter 启动器 `launcher_flutter/assets/branding/app.png` 字节一致（`tests/documentation.test.js` 校验），同时用于页头、页脚和 favicon。图标原创角色作者为上善无形，本项目图标为二创作品；署名与使用边界见 `docs/NOTICE.md`。
- 01 / 02 / 03 角色场景使用项目现有鲸鱼娘素材：`assets/stickers/开心/whale-02078503148a8b78.png`、`assets/stickers/傲娇/whale-05e27f4bea539577.png`、`assets/stickers/傲娇/whale-fc820657b91d8fa7.png`。在 `website/images/` 保存 WebP 网页副本（共约 197 KiB），原图未修改。
- 不引入未授权字体、图片、视频或第三方脚本；新增外部素材需先确认许可证并补充署名。
- 未提供头像时显示用户名首字母。已有团队成员头像为对应 GitHub 个人资料头像的本地快照，保存在 `images/team/`，仅用于对应成员身份展示，不作为可再分发的通用素材。成员名称、职责和寄语来自团队确认；不公开提交邮箱。
- 插件市场结构参考 dshmarket.com；打赏、公示的信息组织参考 PRTS、企鹅物流、Thunderbird 与 VideoLAN，未复制其图片、收款码、样式或源代码。没有可靠截图、许可、检测报告时不伪造信息。

### 视觉与动效

白底配色参考 [Colorhero 的 Warm Neutral Light](https://colorhero.io/blog/modern-ui-color-schemes-users-love) 和 [Recolor 的 Sea glass 系列](https://recolor.page/palettes/teals/)，按鲸鱼主题调整为：白色 `#FFFFFF`、墨青 `#183332`、深青按钮 `#175C56`、海盐表面 `#F3F7F6`，辅以浅绿 `#EEF5F1` 与暖白 `#F6F4EF`。网页文字与按钮对比需按实际 token 检查，参考网站的结论不代替本项目验证。

首屏直接显示。下方卡片首次接近视口时轻微上移并淡入，回滚时保持可读。页脚「支持者与打赏公示」直达 `support/#public-supporters`。旧版首页和公示页的名单书签也会定位到这里。手机文档目录从左侧打开，关闭时正文位置保持不变。

### 隐私

网站不收集访客数据；仅在浏览器 localStorage 保存主题和动态效果偏好。筛选和排序在浏览器本地进行，字体、图片与头像随官网托管。跳转 GitHub、各支持渠道等外站后适用对应网站的隐私规则；站内公开打赏数据经人工筛选和同意核对。

## 下载中心

Windows 正式版首屏和详情页共用发行文件筛选。版本、完整包文件名和对应 GitHub Release 下载地址一致，文件大小大于零才显示直接下载按钮。跳过未完成上传的附件。安装包不可用时提供版本详情入口。校验值、清单和其他附件在详情中查看。

## 安卓公开测试入口

下载中心默认折叠 Android 测试版。首页链接带有 `#android` 定位，进入后会自动展开。测试 APK 独立发布到 Banan1cee/whale_girl_android，桌面正式版本和更新源保持独立。安卓发版后先核对两个 APK 均可公开下载，再同步上面的 Android 文档、`scripts/build-website.js` 中的 `androidVersion` 和 `tests/website-hub.test.js` 等链接断言。
