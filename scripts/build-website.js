'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { render, releaseVersion } = require('./render-website-releases');
const { releaseContent } = require('./platform-releases');
const { describeError } = require('../src/infra/errors');
const { validateSupport } = require('./website-support');
const { communityOnly } = require('./website-contributors');
const { COMMIT_ID } = require('./fetch-website-data');
const { SNAPSHOT_FILE, validateSnapshot } = require('./website-supporters');
const APP = 'https://github.com/Banan1cee/whale_girl';
const APP_PATH = new URL(APP).pathname;
const MARKET = 'https://github.com/Muzi0336/WG-plugins';
const ORIGIN = 'https://wgirl.zyyc.cc/';
const INDEXES = new Set(['index-v5.json', 'index-personas.json']);
const dateFormat = new Intl.DateTimeFormat('sv-SE', { timeZone: 'Asia/Shanghai', dateStyle: 'short' });
const e = value => String(value ?? '').replace(/[&<>"']/g, char => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[char]);
const date = value => dateFormat.format(new Date(value));
const link = (href, text, className = 'text-link') => `<a class="${className}" href="${e(href)}" target="_blank" rel="noopener noreferrer">${e(text)} <span aria-hidden="true">↗</span></a>`;
const isRelease = item => item && !item.draft && item.tag_name && item.published_at && Number.isFinite(Date.parse(item.published_at));

function releaseSlug(tag) {
  if (!/^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$/.test(tag)) throw new Error('发行版本标识无效');
  return tag;
}

function releaseTitle(item) { return String(item.name || item.tag_name); }
function size(bytes) {
  return bytes >= 1048576 ? `${(bytes / 1048576).toFixed(1)} MiB` : `${(bytes / 1024).toFixed(1)} KiB`;
}

function withoutComments(text) {
  const fragments = [];
  let cursor = 0;
  for (;;) {
    const start = text.indexOf('<!--', cursor);
    if (start === -1) { fragments.push(text.slice(cursor)); break; }
    fragments.push(text.slice(cursor, start));
    // 保留边界，避免删除后将两侧碎片重新拼成 HTML 标记；输出仍须逐段转义。
    fragments.push('\n');
    const end = text.indexOf('-->', start + 4);
    if (end === -1) break;
    cursor = end + 3;
  }
  return fragments.join('');
}

function notes(body) {
  // 不执行发行说明中的 HTML，也不将第三方 Markdown 链接变成可执行 URL。
  const lines = withoutComments(String(body || '此版本未提供更新说明，请查看 GitHub 发行页。')).split(/\r?\n/);
  let code = false;
  let list = false;
  let headingIndex = 0;
  const headings = [];
  const result = [];
  for (const line of lines) {
    if (/^\s*```/.test(line)) {
      if (list) { result.push('</ul>'); list = false; }
      result.push(code ? '</code></pre>' : '<pre><code>'); code = !code; continue;
    }
    if (code) { result.push(e(line) + '\n'); continue; }
    const bullet = /^\s*(?:[-*+]\s+|\d+\.\s+)(.*)$/.exec(line);
    if (bullet) {
      if (!list) { result.push('<ul>'); list = true; }
      result.push(`<li>${e(bullet[1])}</li>`); continue;
    }
    if (list) { result.push('</ul>'); list = false; }
    const heading = /^#{1,6}\s+(.*)$/.exec(line);
    if (heading) {
      const id = `note-${headingIndex++}`;
      headings.push({ id, title: heading[1] });
      result.push(`<h2 id="${id}">${e(heading[1])}</h2>`);
    }
    else if (/^>\s*$/.test(line)) continue;
    else if (/^>/.test(line)) result.push(`<blockquote>${e(line.replace(/^>\s?/, ''))}</blockquote>`);
    else if (line.trim()) result.push(`<p>${e(line)}</p>`);
  }
  if (list) result.push('</ul>');
  if (code) result.push('</code></pre>');
  return { html: result.join('\n'), headings };
}

// 首页是共享导航模板，内页只需调整相对路径和当前栏目。
function siteFrame(home) {
  const header = home.match(/<a class="skip"[\s\S]*?<\/header>/)?.[0];
  const footer = home.match(/<footer class="footer wrap">[\s\S]*?<\/footer>/)?.[0];
  if (!header || !footer) throw new Error('官网模板缺少页头或页脚');
  return (prefix, current) => {
    const relative = html => html.replace(/(href|src)="\.\//g, '$1="' + prefix);
    const nav = header.replace(' aria-current="page"', '')
      .replace('href="./' + current + '"', 'href="./' + current + '" aria-current="page"');
    return { header: relative(nav), footer: relative(footer) };
  };
}

function layout(route, title, description, content, current, frame) {
  const depth = route.split('/').filter(Boolean).length;
  const prefix = depth ? '../'.repeat(depth) : './';
  const { header, footer } = frame(prefix, current);
  const page = route.startsWith('downloads/') && depth > 1 ? 'release' : route.startsWith('plugins/') && depth > 1 ? 'plugin' : depth > 1 ? 'transparency' : route.split('/')[0];
  return `<!doctype html><html lang="zh-CN"><head><meta charset="UTF-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="theme-color" content="#ffffff"><meta name="description" content="${e(description)}"><title>${e(title)} — 鲸鲸 Whale Girl</title><link rel="canonical" href="${ORIGIN}${route}"><link rel="icon" href="${prefix}images/launcher-icon.png" type="image/png"><style>@view-transition { navigation:auto; }</style><script src="${prefix}theme.js"></script><link rel="stylesheet" href="${prefix}style.css"><link rel="stylesheet" href="${prefix}pages.css"><link rel="stylesheet" href="${prefix}polish.css"><script src="${prefix}site-motion.js" defer></script><script src="${prefix}site.js" defer></script>${page === 'guide' ? '<link rel="stylesheet" href="../guide.css"><script src="../guide.js" defer></script><script src="../author-skill.js" defer></script>' : ''}</head><body id="top" class="content-page page-${page}" data-page="${page}">${ambient()}${header}<main id="main" class="wrap page-main">${pageBrand(prefix, page)}${content}</main>${footer}</body></html>\n`;
}

function pageBrand() {
  return '';
}

function ambient() {
  return '<div class="site-ambient" aria-hidden="true"><div class="ambient-glow"></div><svg viewBox="0 0 1400 700" preserveAspectRatio="none"><path class="current current-one" d="M-100 430C200 80 650 850 1500 150"/><path class="current current-two" d="M-100 500C350 150 800 780 1500 240"/><path class="current current-three" d="M-100 550C500 250 900 730 1500 340"/></svg><i class="ambient-dot dot-a"></i><i class="ambient-dot dot-b"></i><i class="ambient-dot dot-c"></i></div>';
}

// 详情页保留名称和说明，类别仅供辅助技术辨识。
function intro(category, title, description) {
  return `<h1 class="page-title">${title}</h1><p class="detail-description"><span class="visually-hidden">${e(category)} · </span>${description}</p>`;
}

const pluginTopics = [
  ['plugins', '安装与启用'],
  ['plugin-permissions', '权限与数据'],
  ['plugin-verification', '来源与校验'],
  ['author-skill', '用 AI 制作插件'],
  ['plugin-submit', '分享与投稿'],
];

function pluginGuide(data) {
  const command = 'npx skills add Muzi0336/WG-plugins --skill whale-plugin-author --agent codex --global';
  return `<section class="page-section" aria-labelledby="plugins">
    <h2 id="plugins">安装与启用插件</h2>
    <ol>
      <li>在<a href="../plugins/">插件市场</a>打开详情，核对作者、功能、客户端兼容范围和权限。先备份重要数据，确认来源可信。</li>
      <li>启动鲸鲸内核，在启动器「插件市场 → 更多操作」开启「插件、人设与主题」总开关（默认关闭）。首次安装前请阅读并确认插件免责声明。</li>
      <li>在「发现」中找到插件并安装。已有 ZIP 时，选「更多操作 → 从本地安装」，直接选择文件，无需解压。</li>
      <li>安装只保存文件。在「已安装」中打开插件，点「启用」并逐项确认授权，再进入「设置」配置。人设包可先预览，再确认应用。</li>
    </ol>
    <p>更新后需要重新启用并确认权限。停用即撤销授权，已经发出的消息等外部操作无法撤回。旧协议插件请先看<a href="#flutter-legacy-plugins">批量升级步骤</a>。</p>
    <p>插件未声明最高版本时，在同一契约代次内跟随最新客户端。超出清单声明的版本或代次范围，插件不会加载或运行。<a href="${APP}/blob/main/docs/插件下载指南.md">完整安装指南 ↗</a></p>

    <h3 id="plugin-permissions">权限等级与数据访问</h3>
    <p>功能插件使用 <code>whale-plugin/1</code> 清单。1–3 级在独立子进程中运行受限 Wasm，通过 <code>whale_plugin</code>（兼容别名 <code>whale</code>）的字节接口读写 JSON，没有文件、网络、进程或宿主调用权限。</p>
    <ul>
      <li><strong>1 级</strong>提供整数工具。</li>
      <li><strong>2 级</strong>提供文本工具，可用作只读 Agent 工具。</li>
      <li><strong>3 级</strong>可生成回复草稿。声明聊天类扩展点或申请读取聊天内容时，需要单独确认「允许访问聊天数据」。</li>
    </ul>
    <p class="guide-note"><strong>4 级 Node.js 插件拥有完整系统权限。</strong>它以当前系统用户权限运行，可以读写文件、访问网络或启动进程。清单中的宿主调用与数据访问只约束经宿主 SDK 发起的调用及宿主提供的数据。启用前需要勾选「我确认授予完整系统权限」。</p>

    <h3 id="plugin-verification">来源、校验与检测记录</h3>
    <p>启动器会核对市场目录、下载地址、安装包摘要和包内清单。官方徽标还会匹配随启动器发布的审核摘要。某个版本是否启用了数字签名，以启动器实际提示为准。</p>
    <p>手动核对 ZIP 时，在下载目录打开 PowerShell，把命令里的文件名换成实际文件名后运行 <code>Get-FileHash -Algorithm SHA256 -LiteralPath '插件文件名.zip'</code>。将输出的 Hash 与详情页的 SHA-256 逐位对照，忽略字母大小写。若不一致，请停止安装。</p>
    <p>请查看对应版本的源码和检测报告。摘要校验、模拟测试和数字签名能帮助核对文件或检查流程，不能保证插件无害，也不能证明作者的真实身份。</p>
    <div class="guide-resources">${link(`${MARKET}/tree/${data.sourceCommit}`, '本次目录快照')}${link(`${MARKET}/actions`, '检测记录')}${link(`${APP}/blob/main/docs/插件免责声明.md`, '第三方插件风险说明')}</div>
    <p>目录同步时间：${date(data.fetchedAt)}（北京时间）</p>

    <h3 id="author-skill">用 AI 制作插件</h3>
    <p>给编码 AI 安装官方 <code>whale-plugin-author</code> 技能，从模板开始制作、测试和打包插件。技能安装在编码工具中，不是安装到鲸鲸，也不会自动启用插件或发送消息。</p>
    <p>使用 Codex 时，先准备 Node.js 22.20.0+ 和 Git。已有同名 Skill 请先备份，再在终端运行下面的命令。</p>
    <div class="author-skill-start">
      <pre id="author-skill-command"><code>${command.split(' ').map(token => `<span>${e(token)}</span>`).join(' ')}</code></pre>
      <button type="button" class="button secondary" data-copy-prompt="author-skill-command" hidden>复制安装命令</button>
      <p class="copy-status" data-copy-status role="status" aria-live="polite"></p>
    </div>
    <div class="guide-resources">${link(`${MARKET}/tree/main/scripts/skills/whale-plugin-author`, '查看官方 Skill')}${link(`${APP}/blob/main/docs/插件作者入门.md`, '插件作者入门与协议速查')}</div>

    <h3 id="plugin-submit">分享人设与投稿插件</h3>
    <p>分享人设 ZIP 无需 GitHub 账号。想让作品出现在公开市场，请先阅读市场规范，再按投稿指南向市场仓库提交。没有账号也可以请协作者代交。</p>
    <div class="guide-resources">${link(`${APP}/blob/main/docs/插件市场规范.md`, '插件市场规范')}${link(`${MARKET}/blob/main/README.md`, '投稿指南')}${link(`${MARKET}/pulls`, '查看投稿记录')}${link(MARKET, '市场仓库')}</div>
  </section>`;
}

function documentIndex() {
  // 只列维护者确认过的资料，避免把开发计划当成已发布功能的操作说明。
  const sections = [
    ['setup-docs', '安装与部署', ['DOWNLOAD|下载与校验', '设置说明', '接入微信', 'linux-deployment|Linux 部署', 'docker/windows-online|Docker（Windows）']],
    ['daily-docs', '聊天与日常使用', ['微信消息后台发送', '群聊主动搭话', '朋友圈实现|朋友圈', '日记功能', '记忆系统', 'knowledge-base|知识库', '搜索模块', 'Agent工具链', '公告与通知', '功能日志']],
    ['extension-docs', '插件与个性化', ['插件下载指南', '插件作者入门', '插件市场规范', '插件安全检测', '插件免责声明', '只读Agent插件工具', '人设打包与分享', '表情包制作与分享', '主题', '主题功能区']],
    ['release-docs', '版本与隐私', ['CHANGELOG|Windows 更新记录', 'linux/CHANGELOG|Linux 更新记录', 'docker/CHANGELOG|Docker 更新记录', 'PRIVACY|隐私政策', 'NOTICE|素材署名与许可', 'BUGS|问题修复记录']],
    ['developer-docs', '开发与维护', ['架构总览', 'GATEWAY|网关协议', '能力契约规范', '统一调度规范', '桥接接口回归复盘', 'linux-wcdb-layout|Linux 数据布局调查', '打包与签名', 'CODE_SIGNING_POLICY|代码签名策略', '强制更新与熔断']],
    ['language-docs', '其他语言', ['README.zh-TW|繁體中文', 'README.en|English', 'README.ja|日本語', 'README.ko|한국어']],
  ];
  const resources = {
    'setup-docs': link(androidDocs + 'TESTING.md', '安卓安装教程') + link(androidDocs + 'COMPATIBILITY.md', '安卓设备兼容')
      + link(`${APP}/blob/main/tools/remote-console/README.md`, '手机远程控制'),
    'release-docs': link(`${APP}/tree/main/docs/licenses`, '第三方许可证'),
    'developer-docs': link(`${APP}/blob/main/CONTRIBUTING.md`, '贡献指南') + link(`${APP}/tree/main/docs/audit`, '审查记录')
      + link(`${APP}/tree/main/docs/5.0更新`, '5.0 开发计划（规划中）'),
  };
  return `<section class="page-section" aria-labelledby="documents">
    <h2 id="documents">文档索引</h2>
    <p>按主题查阅 GitHub 上的完整文档。也可以打开<a href="${APP}/tree/main/docs">全部文档目录 ↗</a>。</p>
    ${sections.map(([id, title, files]) => `<h3 id="${id}">${title}</h3>
      <div class="guide-resources">${files.map(entry => {
        const [file, label = file] = entry.split('|');
        return link(`${APP}/blob/main/docs/${file}.md`, label);
      }).join('')}${resources[id] || ''}</div>`).join('')}
  </section>`;
}

function guidePage(data) {
  const article = `
    <h1 class="page-title">教程文档</h1>
    <p class="guide-lead">第一次使用？按前四节完成安装和配置，让鲸鲸在微信里回复第一条消息。已经装好后，可以直接查找需要的设置。</p>
    <div class="guide-jumps"><a href="#plugins">插件安装</a><a href="#author-skill">用 AI 制作插件</a><a href="#documents">文档索引</a></div>
    <section class="page-section" aria-labelledby="install">
      <h2 id="install">下载与安装</h2>
      <aside class="guide-note"><strong>开始前准备好</strong>
        <ul><li>Windows 10 或 11 电脑，已登录微信 4.x 桌面版</li><li>模型服务商提供的 API Key</li></ul>
        <p>第一次建议用微信小号和测试群。</p>
      </aside>
      <ol class="steps">
        <li><strong>下载安装包。</strong>打开<a href="../downloads/">下载中心</a>，在最新正式版的发行文件里选择以 <code>-setup.exe</code> 结尾的 Windows 安装包。</li>
        <li><strong>运行安装包。</strong>安装路径建议使用英文，例如 <code>D:\\whale-girl</code>。安装包自带运行环境。</li>
        <li><strong>从桌面打开「鲸鲸」。</strong>已有旧版的用户可先阅读<a href="#data">备份与更新说明</a>。</li>
      </ol>
    </section>

    <section class="page-section" aria-labelledby="model">
      <h2 id="model">配置模型</h2>
      <ol class="steps">
        <li>以 DeepSeek 为例，在<a href="https://api-docs.deepseek.com/zh-cn/">DeepSeek 官方 API 文档</a>点「申请一个 API key」，登录平台创建并复制 Key。</li>
        <li>打开「设置 → API 接入 → 聊天」，在「服务商」选择 DeepSeek，填入 API Key，选择可用的模型。使用其他服务商时，选择对应的预设并填写它的 Key。</li>
        <li>保存设置。模型调用按你选择的服务商规则计费，分享截图或日志前请遮住 Key。</li>
      </ol>
    </section>

    <section class="page-section" aria-labelledby="wechat-bridge">
      <h2 id="wechat-bridge">接入微信</h2>
      <ol class="steps">
        <li>在同一台电脑登录要让鲸鲸使用的微信账号。微信和鲸鲸以同一级别的权限运行，通常双击正常打开两个程序即可。</li>
        <li>在鲸鲸点右上角「启动」。打开左侧「微信桥接」，等账号列表出现后，点你要用的账号卡。只有一个账号也建议核对一下昵称。列表为空时点「刷新账号」，并确认微信已登录、主窗口已打开。</li>
        <li>打开「状态」，确认内核已运行、桥接在线、微信账号已确认。回到「设置 → API 接入 → 聊天」，点「测试连通」。模型调用成功后，保持电脑解锁、微信主窗口可用，再测试微信回复。</li>
      </ol>
    </section>

    <section class="page-section" aria-labelledby="first-reply">
      <h2 id="first-reply">测试第一条回复</h2>
      <ol class="steps">
        <li><strong>先测私聊。</strong>用另一个微信号给机器人账号发一句「你好，能看到我吗？」。机器人账号收到消息并发出一条回复后，再测群聊。</li>
        <li><strong>再测群聊。</strong>把两个号加入同一个测试群，用另一个号在输入框里输入 @，从微信弹出的成员列表里选中机器人账号，然后发一句「在吗？」。</li>
        <li><strong>限制发言范围。</strong>如果你只想让它在测试会话回消息，打开「微信桥接 → 发言范围 · 黑白名单」，勾选测试私聊和测试群，再开启「仅允许白名单会话发言」。开启后，空白名单会暂停所有会话发言。需要暂停整个程序时，点右上角「停止」。</li>
      </ol>
    </section>

    <section class="page-section" aria-labelledby="workbench-43">
      <h2 id="workbench-43">工作台功能设置</h2>
      <p>下面按 4.3 的工作台布局说明。正式下载以<a href="../downloads/">下载中心</a>为准。较早版本的同类入口可能在同一页的其他位置。</p>

      <h3 id="wechat-options">微信桥接与群聊</h3>
      <ol class="steps">
        <li><strong>账号。</strong>平常用「微信桥接」的账号卡切换。需要手动填写账号 ID 或调整双开守卫时，再展开「账号与图片兼容」。双开时，核对机器人用的是哪个号再开始测试。</li>
        <li><strong>文字发送。</strong>「自动」优先尝试后台文字发送，能安全回退时才使用前台。微信找不到会话、文字一直发不出时，可在电脑解锁并打开微信主窗口后试「仅前台」。表情包、录制语音和发表朋友圈会切到微信前台；开启朋友圈发表后，页面会直接显示文字也使用前台发送。</li>
        <li><strong>看图和编码。</strong>默认从本地图片缓存取图。配置了看图模型但取不到图时，可展开「账号与图片兼容」试「允许窗口截图（实验性）」，先留在测试会话观察效果。遇到后台文字乱码，再展开「后台发送兼容」检查编码。平时用自动，旧微信的 GBK 和新微信的 UTF-16 都是兼容选项。</li>
        <li><strong>群聊回复和拍一拍。</strong>在「设置 → 高级模式 → 群聊」选择「被点名时回复」或「允许偶尔插话」。后者可调插话概率，例如 0.06 约为 6%。拍一拍在「微信桥接」单独启用，开启后再设置回话和回拍概率。</li>
      </ol>

      <h3 id="personas">人设和主人</h3>
      <ol class="steps">
        <li>在「人设」填写角色名字、性格、职业。希望群里能通过名字叫到它时，务必核对人设名字和微信里别人看到的昵称，或将常用叫法加到别名。</li>
        <li>在「身份关系」搜索自己的微信联系人并点击对应结果，以账号 ID 绑定主人。她喊你什么属于称呼，可另填。</li>
        <li>想补充说话风格时展开「自定义补充提示词」，写一句具体要求，例如「回复简短一点，遇到没把握的事情先问一句」。在「聊天篇幅」调整私聊和群聊的字数，再回测试会话验证。</li>
      </ol>

      <h3 id="stickers">表情包</h3>
      <ol class="steps">
        <li>打开「表情包」，勾选「启用表情包（实验性）」。点击「打开文件夹」，打开要使用的分类目录，将支持的图片或 GIF 放进去，返回启动器点「刷新」。</li>
        <li>在表情包页下方，把测试会话设为「文件传输助手」，保持微信窗口可用，然后点「排队测试发送」。到微信里确认图片确实到了，再回测试私聊试「发个开心的表情包」。</li>
      </ol>

      <h3 id="voice-send">微信语音发送</h3>
      <ol class="steps">
        <li>打开「语音发送」并启用实验性开关。如果 Windows 中没有 VB-CABLE 设备，点击页面底部的「安装 VB-CABLE 官方驱动」，在驱动窗口点 <strong>Install Driver</strong>，按提示重启。</li>
        <li>把微信的麦克风设为 <strong>CABLE Output</strong>，鲸鲸的播放输出选 <strong>CABLE Input</strong>。微信「设置 → 快捷键 → 发语音」和鲸鲸「微信录音快捷键」要设成同一组按键，教程以 <strong>Ctrl+Tab</strong> 为例。</li>
        <li>在鲸鲸选语音厂商，点「打开当前厂商的 Key 页面」，创建并填写语音 Key。以 BreezeBlue 为例，可先用「中英双语版」和「大肥鱼（机灵版）」。聊天模型负责写回复，语音模型负责把回复读出来。</li>
        <li>先测 API Key，再点「发送测试语音到文件传输助手」。等测试结束后，到文件传输助手点开听。能听到声音后，再调随机发送概率，或在测试私聊里说「发一条语音听听」。</li>
      </ol>

      <h3 id="moments">朋友圈</h3>
      <ol class="steps">
        <li><strong>先读缓存。</strong>在「朋友圈」点「读取最近 20 条」。想筛某条动态就输入正文关键词，想只看自己的动态就勾「只看自己」。读不到时，可先在微信打开朋友圈让本地缓存更新，再回来读。</li>
        <li><strong>手动互动。</strong>在「读取本地缓存」填一个有辨识度的正文关键词，再展开「手动互动」，填写发布者在朋友圈里显示的准确昵称并选择动作。评论时填写正文，回复评论时再填写被回复人的昵称。点「执行所选互动」后，到微信里核对结果。状态未确认时先检查，避免重复操作。</li>
        <li><strong>试发表。</strong>用测试号勾选「启用朋友圈发表（强制前台）」并保存，保持电脑解锁，点「立即发表一条」。这一步会真实发表，文案可能参考近期聊天，包含群聊、私聊与主人对话。</li>
        <li><strong>设置定时和配图。</strong>测试成功后再勾选「定时自动发表」，填写间隔和每天上限并保存。初次可设为每天最多 1 条。想配图时打开开心、傲娇或炸毛图片目录，放入 PNG 或 JPG，再选「按情绪配一张图片」。</li>
      </ol>

      <h3 id="reminders">日记、提醒和主动搭话</h3>
      <p>打开「主动与提醒」。先在人设里绑定主人。不同功能各有开关，建议先单独测试一项。日记可以先试写一篇，再决定是否每天自动写和是否发给主人。主动搭话可以先选「只找主人」，确认接收对象后再调整时间段和次数。</p>
    </section>

    <section class="page-section" aria-labelledby="troubleshooting">
      <h2 id="troubleshooting">常见问题</h2>
      <details><summary>微信账号没识别，或者桥接起不来</summary><p>先确认微信已在同一台电脑登录，微信和鲸鲸以同一级别权限运行。回到「微信桥接」检查账号选择和日志，再启动一次。</p></details>
      <details><summary>桥接在运行，但鲸鲸没回复</summary><p>先从另一个微信号在测试群实际 @ 机器人账号，确认测试群在允许发言范围内。再看日志有没有收到这条消息，以及模型请求是否报错。鉴权报错时核对服务商与 Key，余额或限流报错时检查服务商账户。</p></details>
      <details><summary>日志显示生成了回复，微信里没有消息</summary><p>确认电脑没有锁屏、微信窗口没有最小化，且桥接绑定的是测试群里的机器人账号。查看「微信桥接」日志里的发送结果。</p></details>
      <p>还卡住时，打开「诊断 → 导出日志」，提交鲸鲸版本、微信版本和复现步骤。发送前检查日志及截图里的账号、Key 和聊天原文。<a href="${APP}/issues">去 GitHub 反馈</a></p>
    </section>

    <section class="page-section" aria-labelledby="phone-control">
      <h2 id="phone-control">手机远程控制</h2>
      <p>适用于包含手机控制台的鲸鲸版本，例如 4.2.0。使用普通权限启动微信和鲸鲸，电脑与手机要能加入同一个 Tailscale 网络。</p>
      <ol class="steps">
        <li>安装时保留「安装手机远程控制」。打开安装目录中的「手机远程控制」文件夹。如果希望让手机启动内核，在鲸鲸「状态」页展开「主机与远程控制」，勾选「允许手机启动内核」。</li>
        <li>在电脑双击「1 - 下载或安装 Tailscale」。手机也安装 Tailscale，确认两台设备已连接到同一个网络。</li>
        <li>双击「2 - 一键打开控制台」，记下配对 Key，保持窗口开启。再双击「3 - 一键复制手机访问地址」，按提示完成首次授权。</li>
        <li>在手机浏览器打开复制的地址，输入配对 Key。能看到「主机」状态，就完成配对。配对 Key 只在自己的设备上使用。</li>
      </ol>
      <details><summary>手机打不开地址，或电脑显示离线</summary><p>检查手机的 Tailscale 已连接，并确认电脑在线且第 2 步窗口仍开着。遇到 DNS 错误时核对手机的 Tailscale DNS 设置。电脑睡眠或断网会让控制台离线，锁屏也会影响依赖截图的功能。</p></details>
      <p><a href="${APP}/blob/main/tools/remote-console/README.md">查看手机控制的完整排障说明</a></p>
    </section>

    ${pluginGuide(data)}

    <section class="page-section" aria-labelledby="data">
      <h2 id="data">备份、更新与隐私</h2>
      <p>更新前请退出启动器、内核和桥接，复制完整安装目录到另一处。至少保存完整 <code>data/</code>（包含记忆、<code>data/config.json</code>、<code>data/plugins/</code>）以及旧版根目录的 <code>config.json</code>（若存在）。常规更新可在启动器里点「检查更新」。备份可能包含聊天、记忆、配置和密钥，请仅保存在自己的设备上。</p>
      <p>记忆保存在本机。调用配置好的云模型时，模型请求会发往对应服务商。详见<a href="${APP}/blob/main/docs/PRIVACY.md">鲸鲸隐私政策</a>。</p>
    </section>
    <section class="page-section" aria-labelledby="recovery">
      <h2 id="recovery">升级与恢复</h2>
      <h3 id="wpf-upgrade">从 4.2.1 升级到 4.3</h3>
      <p>以下是 Windows WPF 启动器从 4.2.1 升到 4.3 的历史流程。直接使用 Flutter 启动器请参见<a href="#flutter-legacy-plugins">旧插件升级</a>。请先核对下载中心的正式发布版本；开发中的版本不等于已发布版本。</p>
      <ol>
        <li><strong>更新前备份。</strong>退出鲸鲸及桥接，复制完整安装目录，并保留这份升级前的完整备份。不要只备份启动器 EXE，也不要让两个版本同时使用同一份数据。</li>
        <li><strong>安装并首次启动。</strong>从启动器检查更新，或在<a href="../downloads/">下载中心</a>下载官方安装包并选择原安装目录。安装器保留用户数据，但首次启动会转换旧记忆，并扫描旧协议插件。</li>
        <li><strong>等待记忆转换。</strong>首次启动会在内核和桥接启动前自动检查旧记忆，校验备份 <code>data/backups/memory-pre-v3-*.zip</code>，默认保留 30 天。它只覆盖记忆文件，不能替代完整备份，也不包含全部配置和插件。转换失败时会保留备份、原目录和提示信息并阻止启动，下次启动自动重试；不要直接删除数据或锁文件。</li>
        <li><strong>旧版插件迁移。</strong>此 Windows 历史版本由 WPF 启动器自动停用旧协议插件，并尝试换成同 ID、同作者的兼容包。直接升级至 Flutter 启动器时，请使用下方的批量升级步骤。</li>
        <li><strong>检查实际使用。</strong>核对模型与微信配置、记忆数量和插件设置，测试一条私聊回复，确认正常后再继续使用；妥善保留升级前备份。</li>
      </ol>
      <h3 id="flutter-legacy-plugins">Flutter 启动器的旧插件升级（4.6.0 起）</h3>
      <ol>
        <li>升级前退出鲸鲸、内核和桥接，备份整个安装目录。至少保留完整 <code>data/</code> 和旧版根目录的 <code>config.json</code>（若存在）。</li>
        <li>在「插件市场 → 已安装」选择「预览全部升级」。市场需要提供同 ID、同作者且适用当前鲸鲸版本的新协议包。</li>
        <li>核对可保留和需重填的设置，选择「备份并全部升级」。启动器逐项校验备份、安装停用的新版，并在列表中汇总结果。备份在插件所在数据目录的 <code>backups/plugin-pre-protocol/</code> 内。请在新版插件设置中重新配置密钥并确认权限。</li>
        <li>旧包无法识别、没有兼容新版或下载失败时，原件会保留。升级中断后，重新打开市场并刷新以恢复或确认结果。</li>
      </ol>
      <h3 id="restore">更新失败或需要手工恢复旧版</h3>
      <ol>
        <li>完全退出启动器、内核与桥接，把当前完整目录另存，保留升级后新增的数据与错误提示。</li>
        <li>优先恢复升级前复制的整个安装目录；也可从<a href="../downloads/">官网下载历史安装包</a>安装到单独目录，再恢复与该版本配套的升级前完整数据和配置。</li>
        <li>只启动恢复后的一个实例，核对配置、记忆与微信连接。不要将升级后的新记忆格式直接覆盖给旧程序，也不要混合新旧插件目录。</li>
      </ol>
      <p>只有记忆 ZIP 时，请先解压到独立临时目录核对内容；它不能还原完整安装环境。没有升级前完整备份时，保留当前数据并联系项目维护者，根据提示排查，避免反复覆盖。启动器不再提供历史版本入口，恢复说明和历史下载统一在官网维护。</p>
    </section>
    ${documentIndex()}
  `;
  // 目录直接取正文标题，保留已有深链接，新增小节时无需另写一份导航。
  const groups = { install: '快速上手', 'workbench-43': '日常使用', troubleshooting: '排障与远程控制', plugins: '插件与人设', data: '数据与版本', documents: '参考资料' };
  const labels = { ...Object.fromEntries(pluginTopics), 'flutter-legacy-plugins': 'Flutter 旧插件升级', restore: '手工恢复旧版' };
  let toc = '';
  const content = article.replace(/<h([23]) id="([a-z0-9-]+)">([^<]+)<\/h\1>/g, (heading, level, id, title) => {
    if (groups[id]) toc += `<strong>${groups[id]}</strong>`;
    toc += `<a class="level-${level}" href="#${id}">${labels[id] || title}</a>`;
    return `<h${level} id="${id}" tabindex="-1">${title}<a href="#${id}" aria-label="定位到${title}">#</a></h${level}>`;
  });
  return `<div class="guide-layout">
    <nav class="guide-nav" aria-label="教程目录">
      <button type="button" hidden aria-controls="guide-index" aria-expanded="false">教程目录<span></span></button>
      <div id="guide-index">
        <input type="search" hidden aria-label="搜索教程" placeholder="搜索教程内容">
        <div class="guide-links">${toc}</div>
        <p hidden role="status">没有匹配的章节，请换个关键词。</p>
      </div>
    </nav>
    <article class="guide-content prose">${content}</article>
  </div>`;
}

function searchFilters(label, placeholder, selects = '') {
  return `<div class="filter-bar" data-filters hidden><label class="search-field">${e(label)}<input type="search" placeholder="${e(placeholder)}" autocomplete="off"></label>${selects}</div><p class="filter-status" id="filter-status" role="status" aria-live="polite"></p>`;
}

function selectFilter(label, key, options) {
  return `<label>${e(label)}<select data-key="${key}"><option value="">全部</option>${options.map(([value, text]) => `<option value="${e(value)}">${e(text)}</option>`).join('')}</select></label>`;
}

// 小头像随页面到达，旧浏览器仍可选择原始 PNG。
function memberAvatar(member, prefix) {
  if (!member.avatarWebp && !member.avatarPng) {
    return `<span class="person-avatar person-initial" aria-hidden="true">${e(member.login[0].toUpperCase())}</span>`;
  }
  const png = `<img class="person-avatar" src="${prefix}images/team/${e(member.avatar || member.login)}.png" alt="" width="96" height="96">`;
  if (!member.avatarWebp) return png;
  return `<picture><source type="image/webp" srcset="data:image/webp;base64,${member.avatarWebp}">${png}</picture>`;
}

function contributionText(person) {
  return [person.pullRequests && `贡献 ${person.pullRequests} 项改动`, person.issues && `提交 ${person.issues} 条反馈`].filter(Boolean).join(' · ');
}

function teamCards(team, prefix, preview = false) {
  // 成员数组按加入顺序维护。仓库活动只用于致谢，不决定团队顺序。
  const heading = preview ? 'h3' : 'h2';
  const cards = team.members.map(member => {
    const badge = member.founder ? '<span class="founder-label">创始人</span>' : '';
    const message = member.message ? `<blockquote><span class="message-label">个人寄语</span>${e(member.message)}</blockquote>` : '';
    const work = member.work?.map(item => link(`${APP}/pull/${item.pr}`, item.title)).join('') || '';
    const roles = member.role.split(' · ').map(role => `<span>${e(role)}</span>`).join(' · ');
    return `<article class="person-card">
      <div class="person-heading">${memberAvatar(member, prefix)}
        <div><${heading}>${e(member.name || member.login)}${badge}</${heading}>
          ${link(`https://github.com/${member.login}`, '@' + member.login)}</div>
      </div>
      <div class="person-bio"><p class="person-role">${roles}</p>
        ${preview ? '' : message + (work ? `<div class="person-work">${work}</div>` : '')}
      </div>
    </article>`;
  });
  return `<div class="team-grid ${preview ? 'team-preview' : 'team-timeline'}">${cards.join('')}</div>`;
}

// Android has an independent prerelease channel. Keep it out of desktop update feeds.
const androidRepo = 'https://github.com/Banan1cee/whale_girl_android';
const androidVersion = '0.8.1';
const androidDocs = `${androidRepo}/blob/v${androidVersion}/docs/`;

function androidDownload() {
  const repo = androidRepo;
  const version = androidVersion;
  const files = repo + '/releases/download/v' + version;
  return ['<details id="android" class="android-download"><summary>',
    '<strong>Android ' + version + '</strong><span class="tag">测试版</span>',
    '<span class="android-action">下载 APK</span></summary><div class="android-body"><div>',
    '<p><strong>目前仍在测试阶段，尚非正式版。</strong>请保持竖屏、亮屏解锁。建议先用备用机测试一个私聊。启用自动回复会真实发送消息，并可能产生模型费用。</p>',
    '<p>已设置 TalkBack 快捷方式时，同时长按音量＋和音量－约 3 秒即可启停。不同机型的设置可能不同。</p>',
    '<div class="android-help"><a class="text-link" href="' + androidDocs + 'TESTING.md">安装教程 ↗</a>',
    '<a class="text-link" href="' + androidDocs + 'COMPATIBILITY.md">设备兼容 ↗</a>',
    '<a class="text-link" href="' + repo + '/releases/tag/v' + version + '">版本说明和校验值 ↗</a></div></div>',
    '<div class="android-files"><a class="button" href="' + files + '/WhaleGirl-' + version + '.apk">下载通用版 APK</a>',
    '<a class="button secondary" href="' + files + '/WhaleGirl-' + version + '-arm64-v8a.apk">下载 ARM64 版 APK</a>',
    '<p>两个包任选其一。机型不确定时选通用版。</p></div></div></details>'].join('');
}

function downloads(releases, latest) {
  const years = [...new Set(releases.map(item => date(item.published_at).slice(0, 4)))].sort().reverse();
  return '<h1 class="page-title">下载中心</h1>'
    + `<div class="download-overview"><section class="highlight-panel"><div><span class="tag"><span class="live-dot"></span>Windows 正式版</span><h2>${e(releaseTitle(latest))}</h2><p>发布于 ${date(latest.published_at)} · Windows · ${latest.assets?.length || 0} 个发行文件</p><a class="button" href="./${releaseSlug(latest.tag_name)}/">查看下载与更新说明 <span aria-hidden="true">↗</span></a></div><span class="release-mark" aria-hidden="true">${e(releaseVersion(latest.tag_name))}</span></section><aside class="install-brief info-panel"><p class="eyebrow">FIRST HELLO</p><h2>首次安装</h2><ol><li>下载对应版本的安装文件</li><li>准备微信账号与模型 API Key</li><li>在桌面启动器中配置并启动</li></ol><a class="text-link" href="../guide/#install">阅读安装教程 <span aria-hidden="true">↗</span></a></aside></div>`
    + androidDownload()
    + `<section class="page-section" aria-labelledby="history-heading"><div class="section-heading"><div><p class="eyebrow">RELEASE ARCHIVE</p><h2 id="history-heading">下载历史</h2></div>${link(`${APP}/releases`, 'GitHub 发行记录')}</div>`
    + searchFilters('搜索版本', '版本号或更新标题', selectFilter('发布年份', 'year', years.map(year => [year, year])) + selectFilter('发行类型', 'kind', [['stable', '正式版'], ['preview', '预览版']]))
    + `<div class="archive-list">${releases.map(item => `<article class="archive-row" data-filter-item data-search="${e(item.tag_name + ' ' + releaseTitle(item))}" data-year="${date(item.published_at).slice(0, 4)}" data-kind="${item.prerelease ? 'preview' : 'stable'}"><div class="archive-version"><span class="timeline-dot"></span><strong>${e(item.tag_name)}</strong><span>${item.prerelease ? '预览版' : item.tag_name === latest.tag_name ? '最新正式版' : '正式版'}</span></div><div class="archive-description"><h3><a href="./${releaseSlug(item.tag_name)}/">${e(releaseTitle(item))}</a></h3><span>${item.assets?.length || 0} 个发行文件</span></div><time datetime="${date(item.published_at)}">${date(item.published_at)}</time><a class="text-link" href="./${releaseSlug(item.tag_name)}/" aria-label="查看 ${e(item.tag_name)} 下载页面">版本详情 <span aria-hidden="true">↗</span></a></article>`).join('')}</div><p class="empty-state" id="filter-empty" hidden>没有找到符合条件的版本，试试其他关键词。</p></section>`;
}

function packageHint(name) {
  if (!/\.(exe|tar\.gz|dmg|apk)$/.test(name)) return '';
  const slim = /-slim\./.test(name);
  if (name.startsWith('whale-girl-') && name.endsWith('.exe')) {
    return slim ? '精简包 · 仅供启动器复用已有运行环境' : '完整包 · 首次安装、覆盖升级或修复运行环境';
  }
  if (name.startsWith('whale-docker-')) return slim ? '精简包 · 更新现有容器' : '完整包 · 首次在线部署';
  return slim ? '精简包 · 复用已有运行环境' : '完整包 · 首次安装或修复运行环境';
}

function releasePage(item, latest) {
  const slug = releaseSlug(item.tag_name);
  const { banner, body } = releaseContent(item);
  const renderedNotes = notes(body);
  const assets = (item.assets || []).filter(asset => {
    try {
      const url = new URL(asset.browser_download_url);
      return url.protocol === 'https:' && url.origin === 'https://github.com' && !url.username && !url.password
        && url.pathname.startsWith(`${APP_PATH}/releases/download/${encodeURIComponent(item.tag_name)}/`)
        && Number.isSafeInteger(asset.size) && asset.size >= 0;
    } catch { return false; }
  });
  const installer = assets.find(file => /^whale-girl-.*-setup\.exe$/i.test(file.name) && !/-slim[.-]/i.test(file.name));
  const other = assets.filter(file => file !== installer);
  const hash = file => /^sha256:[a-f0-9]{64}$/i.test(file.digest || '')
    ? `<p class="hash">SHA-256 <code>${e(file.digest.slice(7))}</code></p>` : '';
  const download = installer ? `<h2>Windows 完整包</h2>
    ${link(installer.browser_download_url, '下载 Windows 安装包 · ' + size(installer.size), 'button')}
    <p class="installer-name">${e(installer.name)}</p><p>${packageHint(installer.name)}</p><p>已安装鲸鲸？可在启动器中「检查更新」。</p>` : '<h2>下载文件</h2>';
  const files = other.map(file => `<article class="asset-row">${link(file.browser_download_url, file.name)}
    <p>${packageHint(file.name)} ${size(file.size)}</p>${hash(file)}</article>`).join('');
  return (banner ? `<a href="../../" aria-label="鲸鲸官网"><img class="release-banner" src="../../${e(banner.image)}" alt="${e(banner.alt)}" width="2172" height="724"></a>` : '')
    + `<a class="back-link" href="../">← 全部发行版本</a>`
    + intro(item.prerelease ? 'PREVIEW RELEASE' : 'WHALE GIRL / RELEASE', e(releaseTitle(item)), `<time datetime="${date(item.published_at)}">${date(item.published_at)}</time> · ${item.prerelease ? '预览版' : '正式版'}`)
    + (item.prerelease ? '<div class="notice">这是预览版本，可能存在不稳定行为。安装前请备份配置与数据。</div>' : item.tag_name !== latest.tag_name ? '<div class="notice">这是历史版本，可能缺少后续修复。恢复旧版前请阅读<a href="../../guide/#recovery">升级与恢复步骤</a>，并使用配套的升级前完整备份。</div>' : '')
    + `<div class="release-layout"><section class="release-notes"><p class="eyebrow">WHAT CHANGED</p><h2>完整更新说明</h2>${renderedNotes.html}</section>
      <aside class="release-downloads info-panel">${download}
      ${renderedNotes.headings.length ? `<nav class="note-toc" aria-label="更新说明目录"><h3>本页目录</h3>${renderedNotes.headings.map(heading => `<a href="#${heading.id}">${e(heading.title)}</a>`).join('')}</nav>` : ''}
      ${installer ? `<details class="release-files"><summary>其他文件与校验信息</summary>${hash(installer)}${files}</details>`
    : files || '<p>此版本未附带可下载文件，请查看原始发行页。</p>'}
      <div class="stack-links">${link(`${APP}/releases/tag/${encodeURIComponent(slug)}`, '原始发行页')}${link(`${APP}/blob/main/docs/DOWNLOAD.md`, '下载与校验指南')}</div></aside></div>`;
}

function pluginKind(item) { return item.Kind === 'persona' ? 'persona' : 'plugin'; }
const kinds = { persona: '人设预设', plugin: '插件' };

function atLeastVersion(value, minimum) {
  const parts = releaseVersion(String(value)).split('.');
  if (!parts.every(part => /^\d+$/.test(part))) return false;
  const floor = minimum.split('.').map(Number);
  for (let i = 0; i < Math.max(parts.length, floor.length); i += 1) {
    const difference = Number(parts[i] || 0) - (floor[i] || 0);
    if (difference) return difference > 0;
  }
  return true;
}

function validatePlugins(plugins, commit) {
  if (!Array.isArray(plugins) || !COMMIT_ID.test(commit)) throw new Error('插件市场快照无效');
  const ids = new Set();
  return plugins.map(item => {
    if (!/^[a-z][a-z0-9-]{0,79}$/.test(item.Id) || ids.has(item.Id)) throw new Error('插件 ID 无效或重复');
    ids.add(item.Id);
    if (!INDEXES.has(item.SourceIndex) || ![1, 5].includes(item.Api) || !item.Name || !item.Author
      || !/^\d+\.\d+\.\d+(?:\.\d+)?$/.test(item.Version) || !/^\d+\.\d+\.\d+(?:\.\d+)?$/.test(item.MinAppVersion)
      || (item.MaxAppVersion !== undefined && !/^\d+\.\d+\.\d+(?:\.\d+)?$/.test(item.MaxAppVersion))
      || !/^[a-f0-9]{64}$/i.test(item.Sha256)) throw new Error(`插件清单无效：${item.Id}`);
    // 兼容上界和分段范围只做展示与核对，不参与下载校验；写错不如不写，所以格式和先后顺序都要挡。
    if (item.MaxAppVersion !== undefined && !atLeastVersion(item.MaxAppVersion, item.MinAppVersion)) {
      throw new Error(`插件兼容区间无效：${item.Id}`);
    }
    if (item.AppCompatibility !== undefined) {
      const ranges = item.AppCompatibility;
      if (!Array.isArray(ranges) || ranges.length < 1 || ranges.length > 2
        || ranges.some(range => !range || ![1, 2].includes(range.appEpoch)
          || !/^\d+\.\d+\.\d+(?:\.\d+)?$/.test(range.minAppVersion)
          || (range.maxAppVersion !== undefined && (!/^\d+\.\d+\.\d+(?:\.\d+)?$/.test(range.maxAppVersion)
            || !atLeastVersion(range.maxAppVersion, range.minAppVersion))))
        || new Set(ranges.map(range => range.appEpoch)).size !== ranges.length) {
        throw new Error(`插件兼容范围无效：${item.Id}`);
      }
    }
    const persona = item.Kind === 'persona';
    if (item.SourceIndex !== (persona ? 'index-personas.json' : 'index-v5.json')
      || (item.Kind && !['plugin', 'persona'].includes(item.Kind))
      || (persona && item.Api !== 1) || (!persona && (item.Api !== 5 || !item.Level || ![1, 2, 3, 4].includes(item.Level)))) {
      throw new Error(`插件类型与目录不符：${item.Id}`);
    }
    if (item.Hooks || item.Permissions) throw new Error(`旧接口字段不能进入市场目录：${item.Id}`);
    if (item.Level === 1 && !atLeastVersion(item.MinAppVersion, '4.3.0')) throw new Error(`插件最低客户端须为 4.3.0 或以上：${item.Id}`);
    const packageName = `${item.Id}-${item.Version}.zip`;
    const validDownloads = [`https://raw.githubusercontent.com/Muzi0336/WG-plugins/main/packages/${packageName}`, `https://raw.githubusercontent.com/Muzi0336/WG-plugins/${commit}/packages/${packageName}`];
    if (!validDownloads.includes(item.Download)) throw new Error(`插件下载地址无效：${item.Id}`);
    return { ...item, Download: validDownloads[1] };
  });
}

function pluginCards(plugins, prefix = './') {
  return `<div class="plugin-grid" data-motion-list>${plugins.map((item, index) => `<article class="plugin-card" data-filter-item data-order="${index}" data-name="${e(item.Name)}" data-author="${e(item.Author)}" data-kind="${pluginKind(item)}" data-search="${e([item.Name, item.Id, item.Author, item.Description].join(' '))}"><div class="card-top"><span class="plugin-emblem" aria-hidden="true">${pluginKind(item) === 'persona' ? 'P' : 'W'}<i></i></span><span class="tag">${kinds[pluginKind(item)]}</span>${item.Level ? `<span class="plugin-api">等级 ${e(String(item.Level))}</span>` : ''}</div><h${prefix === './' ? '2' : '3'}><a href="${prefix}${item.Id}/">${e(item.Name)}</a></h${prefix === './' ? '2' : '3'}><p class="plugin-id">${e(item.Id)}</p><p class="plugin-description">${e(item.Description)}</p><dl class="plugin-meta"><div><dt>作者</dt><dd>${e(item.Author)}</dd></div><div><dt>版本</dt><dd>${e(item.Version)}</dd></div><div><dt>${item.MaxAppVersion ? '兼容客户端' : '最低客户端'}</dt><dd>${e(item.MaxAppVersion ? `${item.MinAppVersion} – ${item.MaxAppVersion}` : item.MinAppVersion)}</dd></div></dl><a class="text-link" href="${prefix}${item.Id}/">了解与下载 <span aria-hidden="true">↗</span></a></article>`).join('')}</div>`;
}

function pluginsPage(plugins, data) {
  const categories = [['', '全部插件'], ...Object.entries(kinds)];
  return '<h1 class="page-title">插件市场</h1>'
    + `<div class="catalog-layout"><aside class="catalog-sidebar">
        <h2>分类</h2>
        <div class="category-choices">${categories.map(([key, label]) => `<button type="button" data-kind-choice="${key}" aria-pressed="${key === ''}"><span>${label}</span><span>${key ? plugins.filter(item => pluginKind(item) === key).length : plugins.length}</span></button>`).join('')}</div>
        <nav class="catalog-guides" aria-label="插件教程文档">
          <h2>教程文档</h2>
          ${pluginTopics.map(([id, label]) => `<a${id === 'author-skill' ? ' id="author-skill"' : ''} href="../guide/#${id}">${label}</a>`).join('')}
          <a href="../guide/#documents">全部文档索引</a>
        </nav>
        <div class="sidebar-note">收录不等于安全保证。${link(`${MARKET}/tree/${data.sourceCommit}`, '目录快照 · ' + date(data.fetchedAt))}</div>
      </aside><section class="catalog-content" aria-label="插件目录">`
    + searchFilters('搜索插件', '名称、用途、作者或插件 ID', selectFilter('插件类型', 'kind', Object.entries(kinds)) + '<label>排序<select data-sort><option value="catalog">目录顺序</option><option value="name">名称 A–Z</option><option value="author">作者 A–Z</option></select></label>')
    + (plugins.length ? pluginCards(plugins) : '<p class="empty-state">暂时没有已收录插件，欢迎提交你的作品。</p>')
    + '<p class="empty-state" id="filter-empty" hidden>没有找到符合条件的插件，试试其他关键词或类型。</p></section></div>';
}

// 按清单的完整标识解释申请项。将来的新接口保留原名，避免用相近名称推断权限。
const permissionLabels = {
  'model.prompt': '模型提示词', 'chat.history': '聊天记录',
  'message.send@1': '发送消息', 'message.status@1': '查询发送状态',
  'message.sendImage@1': '发送图片', 'message.sendAudio@1': '发送音频', 'message.sendCover@1': '发送翻唱音频',
  'contacts.list@1': '读取联系人列表', 'memory.recent@1': '读取近期记忆', 'diary.read@1': '读取日记',
  'care.context@1': '读取搭话上下文', 'care.decide@1': '判断是否搭话',
  'persona.read@1': '读取人设', 'persona.write@1': '修改人设',
  'model.complete@1': '调用模型（可能计费）', 'search.query@1': '联网搜索',
  'wechat.status@1': '查看微信状态', 'voice.settings@1': '读取语音设置',
  'plugins.status@1': '查看插件状态', 'features.control@1': '控制功能开关',
  'process.start@1': '启动进程', 'process.status@1': '查看进程状态', 'process.cancel@1': '终止进程',
  'relay.start@1': '启动中继服务', 'relay.status@1': '查看中继状态', 'relay.stop@1': '停止中继服务',
};

function pluginPermissions(item) {
  const rows = [['数据访问', item.DataAccess], ['宿主调用', item.Calls]].filter(([, entries]) => entries?.length);
  if (!rows.length) return '<p>清单未列出额外的数据访问或宿主调用。</p>';
  const render = describe => `<dl class="plugin-access">${rows.map(([label, entries]) =>
    `<div><dt>${label}</dt><dd>${entries.map(describe).join('')}</dd></div>`).join('')}</dl>`;
  const code = name => `<code>${e(name)}</code>`;
  const summary = render(name => Object.hasOwn(permissionLabels, name) ? `<span>${permissionLabels[name]}</span>` : code(name));
  if (!rows.some(([, entries]) => entries.some(name => Object.hasOwn(permissionLabels, name)))) return summary;
  return summary + `<details class="plugin-identifiers"><summary>查看清单标识</summary>${render(code)}</details>`;
}

function pluginDetail(item, data) {
  const persona = pluginKind(item) === 'persona';
  const formatRange = (min, max) => max ? `${min} – ${max}` : `${min} 及以上`;
  const facts = [
    ['作者', item.Author],
    ['兼容客户端', formatRange(item.MinAppVersion, item.MaxAppVersion)],
    ...(persona ? [] : [['权限等级', `${item.Level} 级 · ${item.Level === 4 ? 'Node.js' : '受限 Wasm'}`]]),
    ['许可证', item.License || '目录未声明'],
  ];
  const notice = persona ? '在启动器中预览人设，确认内容后再应用。'
    : {
      1: '此插件在受限的 Wasm 环境运行，提供整数工具。',
      2: '此插件在受限的 Wasm 环境运行，可用作只读 Agent 工具。',
      3: '此插件在受限的 Wasm 环境生成回复草稿。涉及聊天数据时，需要单独确认访问权限。',
      4: '<strong>4 级插件拥有完整系统权限。</strong>它能读写文件、访问网络和启动进程。只启用你信任的插件，停用或卸载无法撤销已完成的操作。',
    }[item.Level];
  const development = !persona && !atLeastVersion(data.latest.tag_name, item.MinAppVersion);
  const icon = persona ? '<circle cx="12" cy="8" r="4"/><path d="M4 21a8 8 0 0 1 16 0"/>'
    : '<path d="M4 4h5a3 3 0 0 1 6 0h5v5a3 3 0 0 0 0 6v5h-5a3 3 0 0 0-6 0H4v-5a3 3 0 0 1 0-6Z"/>';
  return `<article class="plugin-detail">
    <a class="back-link" href="../">← 返回插件市场</a>
    <header class="plugin-heading">
      <span class="plugin-symbol" aria-hidden="true"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linejoin="round" stroke-linecap="round">${icon}</svg></span>
      <div><h1>${e(item.Name)} <span>v${e(item.Version)}</span></h1>
        <p>${persona ? '人设预设' : '功能插件'} · <code>${e(item.Id)}</code></p></div>
    </header>
    <p class="plugin-summary">${e(item.Description)}</p>
    <dl class="plugin-facts">${facts.map(([label, value]) => `<div><dt>${label}</dt><dd>${e(value)}</dd></div>`).join('')}</dl>
    ${item.MaxAppVersion ? `<p class="compat-note">此版本的最高声明版本是 ${e(item.MaxAppVersion)}。请核对客户端的版本和契约代次。</p>` : ''}
    ${item.AppCompatibility ? `<ul class="compat-ranges">${item.AppCompatibility.map(range =>
      `<li>契约代次 ${range.appEpoch} · ${e(formatRange(range.minAppVersion, range.maxAppVersion))}</li>`).join('')}</ul>` : ''}
    ${development ? '<p class="compat-note"><strong>所需客户端功能尚未正式发布。</strong>当前仅供开发测试，请以 GitHub Releases 的实际版本为准。</p>' : ''}
    <p class="plugin-advice">${notice}</p>
    <div class="plugin-actions">${link(item.Download, persona ? '下载人设 ZIP' : '下载插件 ZIP', 'button')}
      <a class="text-link" href="../../guide/#plugins">安装教程 <span aria-hidden="true">→</span></a>
      ${link(`${MARKET}/tree/${data.sourceCommit}/plugins/${item.Id}`, '查看源码')}
    </div>
    ${persona ? '' : `<section class="plugin-section">
      <h2>权限与数据</h2>
      ${pluginPermissions(item)}
      <p>${item.Level === 4 ? '清单只约束通过宿主 SDK 发起的调用和数据访问，无法限制插件直接执行的系统操作。' : '启用前请核对授权，更新后需重新确认。'} <a href="../../guide/#plugin-permissions">查看权限说明 →</a></p>
    </section>`}
    <section class="plugin-section">
      <h2>来源与校验</h2>
      <div class="plugin-digest"><span>SHA-256</span><code>${e(item.Sha256)}</code></div>
      <p>校验值只能确认文件是否一致。请对照对应版本的检测记录，确认来源后再启用。 <a href="../../guide/#plugin-verification">了解校验方式 →</a></p>
      <div class="plugin-sources">${link(`${MARKET}/blob/${data.sourceCommit}/${item.SourceIndex}`, '目录原文')}
        ${link(`${MARKET}/commits/main/plugins/${item.Id}`, '版本记录')}${link(`${MARKET}/actions`, '检测记录')}${link(`${MARKET}/issues`, '反馈问题')}</div>
    </section>
  </article>`;
}

function validDay(value) {
  return typeof value === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(value)
    && Number.isFinite(Date.parse(value)) && new Date(value).toISOString().slice(0, 10) === value;
}
function validateTips(tips) {
  if (!tips || !Array.isArray(tips.entries) || (tips.updatedAt !== null && !validDay(tips.updatedAt))
    || (tips.entries.length && !tips.updatedAt) || Object.keys(tips).some(key => !['updatedAt', 'entries'].includes(key))) throw new Error('打赏公示日期或记录无效');
  const ids = new Set();
  for (const item of tips.entries) {
    if (!/^tip-[a-z0-9-]+$/.test(item.id) || ids.has(item.id) || !validDay(item.date) || item.date > tips.updatedAt
      || typeof item.consent !== 'boolean') throw new Error('打赏公示记录 ID 或日期无效');
    ids.add(item.id);
    if (!Number.isSafeInteger(item.amountMinor) || item.amountMinor <= 0 || item.currency !== 'CNY') throw new Error('打赏金额须为人民币整数分');
    if (item.consent !== true && (item.name || item.message)) throw new Error('未获同意的记录必须匿名且不含留言');
    const allowed = new Set(['id', 'date', 'amountMinor', 'currency', 'name', 'message', 'consent', 'channel']);
    if (Object.keys(item).some(key => !allowed.has(key))) throw new Error('打赏公示含非公开字段');
    if (item.channel !== undefined && !/^[a-z][a-z0-9-]{0,63}$/.test(item.channel)) throw new Error('打赏公示渠道标识无效');
    if ((item.name && typeof item.name !== 'string') || (item.message && typeof item.message !== 'string')) throw new Error('打赏公示名称或留言格式无效');
  }
  if (!Number.isSafeInteger(tips.entries.reduce((sum, item) => sum + item.amountMinor, 0))) throw new Error('打赏金额汇总超出范围');
  return tips;
}

function supportPage(support) {
  const channels = support.channels.filter(channel => channel.enabled);
  const channelCards = channels.map(channel => `<article class="giving-option" data-channel="${e(channel.id)}">
    ${channels.length > 1 ? `<h2>${e(channel.name)}</h2><p>${e(channel.description)}</p>` : ''}
    ${channel.type === 'link' ? link(channel.url, channel.button, 'button') : `<details class="qr-details"><summary class="button secondary">${e(channel.button)} <span aria-hidden="true">＋</span></summary><div class="qr-content"><img src="../${e(channel.image)}" alt="${e(channel.name)}收款二维码" width="240" height="240" loading="lazy">${channel.url ? link(channel.url, '打开支持页面') : ''}</div></details>`}${channel.instructions ? `<p class="channel-instructions">${e(channel.instructions)}</p>` : ''}</article>`).join('');
  return `<section class="support-hero"><div><p class="giving-label">支持我们</p>
    <h1>${e(support.title)}</h1><p>${e(support.lead)}</p>
    ${channelCards || '<p>暂未开放打赏渠道。</p>'}
    <a class="text-link" href="./transparency/">查看打赏公示 ↗</a>
    <a class="text-link" href="./transparency/#public-supporters">支持者名单 →</a></div>
    <img src="../whale.svg" alt="" width="640" height="420"></section>
    <p class="giving-note">自愿打赏，请量力而行。请在对应平台核对收款信息，官网不保存支付凭据，也不会自动确认到账。</p>`
    + `<section class="page-section"><div class="section-heading"><div><p class="eyebrow">参与社区</p><h2>一起完善鲸鲸</h2></div><p>你的时间、经验与创意，同样珍贵。</p></div><div class="contribution-grid">${support.contributions.map((item, index) => `<article class="contribution-card"><span class="contribution-number">0${index + 1}</span><h3>${e(item.title)}</h3><p>${e(item.description)}</p>${item.url.startsWith('https:') ? link(item.url, item.button) : `<a class="text-link" href="../${e(item.url)}">${e(item.button)} <span aria-hidden="true">↗</span></a>`}</article>`).join('')}</div></section>`
    + `<section class="page-section faq-layout"><div><p class="eyebrow">打赏须知</p><h2>关于这份支持</h2><p>${e(support.message)}</p></div><div class="prose">${support.faq.map(item => `<details><summary>${e(item.question)}<span aria-hidden="true">＋</span></summary><p>${e(item.answer)}</p></details>`).join('')}</div></section>`;
}

function tipsPage(tips, support, supporters) {
  const publicCount = supporters?.names.length
    ? `<p>${supporters.names.length} 位公开支持者</p>`
    : '';
  const header = '<a class="back-link" href="../">← 支持我们</a>'
    + '<h1 class="page-title">打赏公示</h1>'
    + '<section class="supporters" id="public-supporters" aria-labelledby="public-supporters-title">'
    + '<div class="supporters-heading"><div><h2 id="public-supporters-title">爱发电公开支持者</h2>'
    + publicCount + '</div>'
    + link('https://ifdian.net/a/Banan1ce?tab=sponsor', '爱发电公开榜单', 'text-link')
    + '</div>' + supporterList(supporters) + '</section>';

  if (!tips.entries.length) {
    return header + '<p class="empty-state">逐笔打赏明细待核对后公布。</p>';
  }

  const rows = [...tips.entries].sort((a, b) => b.date.localeCompare(a.date) || a.id.localeCompare(b.id));
  const years = [...new Set(rows.map(item => item.date.slice(0, 4)))];
  const months = Array.from({ length: 12 }, (_, i) => [String(i + 1).padStart(2, '0'), `${i + 1} 月`]);
  const total = rows.reduce((sum, item) => sum + item.amountMinor, 0);
  const money = value => new Intl.NumberFormat('zh-CN', { style: 'currency', currency: 'CNY' }).format(value / 100);
  const publishedRows = rows.map(item => `<tr data-filter-item data-year="${item.date.slice(0, 4)}" data-month="${item.date.slice(5, 7)}" data-channel="${e(item.channel)}" data-search="${e((item.name || '匿名支持者') + ' ' + (item.message || ''))}" data-amount="${item.amountMinor}"><td><time datetime="${item.date}">${item.date}</time></td><td>${e(item.name || '匿名支持者')}</td><td>${e(support.channels.find(channel => channel.id === item.channel).name)}</td><td class="number-cell">${money(item.amountMinor)}</td><td>${e(item.message || '—')}</td></tr>`).join('');
  return header
    + '<h2 class="section-title">已核对的打赏明细</h2>'
    + `<div class="stats-grid"><div><span>已公示金额</span><strong>${money(total)}</strong></div><div><span>已公示记录</span><strong>${rows.length} 笔</strong></div><div><span>明细更新日期</span><strong>${e(tips.updatedAt)}</strong></div></div>`
    + searchFilters('查找支持者', '公开昵称或留言', selectFilter('年份', 'year', years.map(year => [year, year])) + selectFilter('月份', 'month', months) + selectFilter('渠道', 'channel', support.channels.map(channel => [channel.id, channel.name])))
    + `<p>当前筛选合计 <strong id="filtered-amount">${money(total)}</strong></p>`
    + `<div class="table-scroll" role="region" aria-label="打赏记录表，可横向滚动" tabindex="0"><table class="tips-table"><caption>团队创作打赏记录（人民币）</caption><thead><tr><th scope="col">日期</th><th scope="col">支持者</th><th scope="col">渠道</th><th scope="col" class="number-cell">打赏金额</th><th scope="col">留言</th></tr></thead><tbody>${publishedRows}</tbody></table></div><p id="filter-empty" class="empty-state" hidden>没有找到符合条件的打赏记录。</p><section class="ledger-footer"><div><h2>公示与隐私</h2><p>逐笔记录中的昵称和留言仅经同意后公开。需要更正或匿名时，请联系团队。</p></div><div><p>公示金额按各渠道的打赏记录统计，未扣除手续费。</p>${link(support.contactUrl, '联系团队')}</div></section>`;
}

function teamPage(team) {
  const rows = communityOnly(team.activity, team.members).map(person => {
    const credit = team.contributors.find(item => item.login === person.login);
    return `<li>${link('https://github.com/' + person.login, person.login)}<span>${e(credit?.contribution || contributionText(person))}</span></li>`;
  });
  return `<section aria-labelledby="team-heading"><h1 class="page-title" id="team-heading">团队成员</h1><p class="team-order">按加入时间先后排列</p>${teamCards(team, '../')}</section>
    <section class="page-section" aria-labelledby="thanks-heading">
      <h2 id="thanks-heading">致谢与贡献者</h2>
      <p>感谢以下 ${rows.length} 位社区贡献者</p>
      <ul class="contributor-list">${rows.join('')}</ul>
      <div class="credits-grid"><article class="credit-card"><h3>上善无形</h3><p>图标原创角色作者，本项目图标为二创作品。</p>${link(`${APP}/blob/main/docs/NOTICE.md`, '素材署名与使用说明')}</article><article class="credit-card"><h3>上游开源项目</h3><p>感谢 wechatauto-replica、wxauto 及项目使用的开源工具。</p>${link(`${APP}#acknowledgements`, '查看完整致谢')}</article></div><p class="thanks-line">${e(team.thanks)}</p></section>`;
}

function supporterList(snapshot) {
  if (!snapshot) return '<p class="supporters-note">名单暂未同步，可前往爱发电查看公开榜单。</p>';
  const { syncedAt, names } = snapshot;
  const time = new Intl.DateTimeFormat('zh-CN', {
    timeZone: 'Asia/Shanghai', dateStyle: 'medium', timeStyle: 'short', hourCycle: 'h23',
  }).format(new Date(syncedAt));
  const list = names.length
    ? `<ol aria-label="爱发电支持者，按最近一次发电从早到晚排列">${names.map(name => `<li>${e(name)}</li>`).join('')}</ol>`
    : '<p class="supporters-note">当前没有公开的支持者名单。</p>';
  return list + `<p class="supporters-note">最近同步于 <time datetime="${e(syncedAt)}">${e(time)}</time>（北京时间）</p>`;
}

function buildSite({ root = path.resolve(__dirname, '..'), output, data, tips: suppliedTips, support: suppliedSupport }) {
  const site = path.join(root, 'website');
  const target = path.resolve(output);
  if (target === root || target === site || root.startsWith(target + path.sep) || target.startsWith(site + path.sep)) throw new Error('官网输出目录不能覆盖源码');
  if (!isRelease(data.latest) || data.latest.prerelease || !Array.isArray(data.releases) || !Number.isFinite(Date.parse(data.fetchedAt))) throw new Error('官网发行数据无效');
  const tags = new Set();
  const published = [data.latest, ...data.releases].filter(isRelease);
  const stableTags = new Set(published.filter(item => !item.prerelease).map(item => item.tag_name));
  const releases = published.filter(item => {
    releaseSlug(item.tag_name);
    // 旧启动器固定读取 vX.Y.Z。保留兼容附件地址，下载中心只列同版的 Windows 正式入口。
    if (/^v\d/.test(item.tag_name) && stableTags.has('windows-' + item.tag_name) &&
        item.name?.endsWith('旧版启动器兼容下载')) return false;
    if (tags.has(item.tag_name)) return false;
    tags.add(item.tag_name); return true;
  }).sort((a, b) => Date.parse(b.published_at) - Date.parse(a.published_at));
  const feeds = require('./platform-releases').platformFeeds(releases);
  const windows = releases.find(item => item.tag_name === feeds.windows.tag);
  if (windows) data = { ...data, latest: windows };
  const plugins = validatePlugins(data.plugins, data.sourceCommit);
  const supporters = data.supporters ? validateSnapshot(data.supporters) : null;
  const support = validateSupport(suppliedSupport || JSON.parse(fs.readFileSync(path.join(site, 'content/support.json'), 'utf8')), site);
  const rawTips = validateTips(suppliedTips || JSON.parse(fs.readFileSync(path.join(site, 'content/tips.json'), 'utf8')));
  const tips = { ...rawTips, entries: rawTips.entries.map(item => ({ ...item, channel: item.channel || support.defaultChannel })) };
  if (tips.entries.some(item => !support.channels.some(channel => channel.id === item.channel))) throw new Error('公示记录使用了未登记的支持渠道');
  const team = JSON.parse(fs.readFileSync(path.join(site, 'content/team.json'), 'utf8'));
  team.activity = JSON.parse(fs.readFileSync(path.join(site, 'content/contributors.json'), 'utf8'));
  for (const member of team.members) {
    if (!/^[a-z0-9-]+$/i.test(member.login)) throw new Error('官网成员账号无效');
    const avatar = member.avatar || member.login;
    if (typeof avatar !== 'string' || !/^[a-z0-9-]+$/i.test(avatar)) throw new Error('官网成员头像无效');
    member.avatarPng = fs.existsSync(path.join(site, 'images/team', avatar + '.png'));
    const file = path.join(site, 'images/team', avatar + '.webp');
    if (fs.existsSync(file)) member.avatarWebp = fs.readFileSync(file, 'base64');
  }
  let home = render(fs.readFileSync(path.join(site, 'index.html'), 'utf8'), data.latest, releases, { localLinks: true });
  const preview = fs.readFileSync(path.join(site, 'images/whale-summer-preview.jpg'), 'base64');
  home = home.replace('class="hero-art seaside"', `class="hero-art seaside" style="--seaside-preview:url(data:image/jpeg;base64,${preview})"`);
  const fill = (name, content) => {
    const slot = new RegExp(`<!-- hub:${name} -->[\\s\\S]*?<!-- /hub:${name} -->`);
    if (!slot.test(home)) throw new Error(`官网模板缺少内容槽：${name}`);
    home = home.replace(slot, () => content);
  };
  fill('stars', Number.isSafeInteger(data.stars) && data.stars >= 0 ? `<span class="star-count">${data.stars}</span>` : '');
  fill('team', teamCards(team, './', true));
  fill('supporters', supporterList(supporters) + (supporters?.names.length
    ? '<div class="support-pages"><a href="./support/transparency/#public-supporters">查看全部支持者 →</a><div hidden><button aria-label="上一页">←</button><span aria-live="polite"></span><button aria-label="下一页">→</button></div></div>' : ''));
  fill('plugins', plugins.length ? pluginCards(plugins.slice(0, 3), './plugins/') : '<p>社区创作正在生长，欢迎提交你的插件。</p>');
  fill('thanks', `<p class="thanks-line wrap">${e(team.thanks)}</p>`);
  fill('overview', `<div class="overview-grid"><a href="./downloads/"><span>最新正式版</span><strong>${e(data.latest.tag_name)}</strong><span>下载与完整更新 ↗</span></a><a href="./plugins/"><span>社区插件</span><strong>${plugins.length}<em> 个</em></strong><span>发现新的可能 ↗</span></a><a href="./team/"><span>一起创造</span><strong>${team.members.length}<em> 位成员</em></strong><span>认识开发团队 ↗</span></a><a href="./support/"><span>持续的创作</span><strong>与你一起</strong><span>支持团队 ↗</span></a></div>`);
  fs.mkdirSync(target, { recursive: true });
  fs.cpSync(site, target, { recursive: true });
  const frame = siteFrame(home);
  function write(route, title, description, content, current) {
    const folder = path.join(target, route);
    fs.mkdirSync(folder, { recursive: true });
    fs.writeFileSync(path.join(folder, 'index.html'), layout(route, title, description, content, current, frame));
  }
  fs.mkdirSync(path.join(target, 'updates'), { recursive: true });
  feeds['linux-desktop'] = require('./platform-releases').platformFeeds(releases, { desktop: true }).linux;
  for (const [key, feed] of Object.entries(feeds)) {
    fs.writeFileSync(path.join(target, 'updates', key + '.json'), JSON.stringify(feed));
  }
  fs.writeFileSync(path.join(target, 'index.html'), home);
  if (supporters) fs.writeFileSync(path.join(target, SNAPSHOT_FILE), JSON.stringify(supporters) + '\n');
  else fs.rmSync(path.join(target, SNAPSHOT_FILE), { force: true });
  write('downloads/', '下载中心与历史版本', '鲸鲸 Windows 正式版、安卓测试版与历史安装文件。', downloads(releases, data.latest), 'downloads/');
  for (const item of releases) write(`downloads/${releaseSlug(item.tag_name)}/`, releaseTitle(item), '查看这个版本的更新说明与官方发行文件。', releasePage(item, Object.values(feeds).some(feed => feed.tag === item.tag_name) ? item : data.latest), 'downloads/');
  write('guide/', '教程文档', '安装鲸鲸、配置模型、接入微信、测试第一条回复并设置手机远程控制，查阅插件、权限、投稿与开发文档。', guidePage(data), 'guide/');
  write('plugins/', '插件市场', '浏览鲸鲸社区插件，了解来源、权限与兼容范围。', pluginsPage(plugins, data), 'plugins/');
  for (const item of plugins) write(`plugins/${item.Id}/`, item.Name, item.Description, pluginDetail(item, data), 'plugins/');
  write('support/', '支持团队创作', support.lead, supportPage(support), 'support/');
  write('support/transparency/', '打赏公示', '查看鲸鲸的爱发电公开支持者与已核对的打赏记录。', tipsPage(tips, support, supporters), 'support/');
  write('team/', '团队成员与致谢', '认识鲸鲸的开发团队与社区贡献者。', teamPage(team), 'team/');
  const routes = ['', 'downloads/', 'guide/', 'plugins/', 'support/', 'support/transparency/', 'team/', ...releases.map(item => `downloads/${releaseSlug(item.tag_name)}/`), ...plugins.map(item => `plugins/${item.Id}/`)];
  fs.writeFileSync(path.join(target, 'sitemap.xml'), `<?xml version="1.0" encoding="UTF-8"?><urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">${routes.map(route => `<url><loc>${e(ORIGIN + route)}</loc></url>`).join('')}</urlset>\n`);
  fs.writeFileSync(path.join(target, 'robots.txt'), `User-agent: *\nAllow: /\nSitemap: ${ORIGIN}sitemap.xml\n`);
  return { releases: releases.length, plugins: plugins.length, pages: routes.length };
}

if (require.main === module) {
  const [input, output] = process.argv.slice(2);
  if (!input || !output) throw new Error('用法：node scripts/build-website.js <数据 JSON> <输出目录>');
  try { console.log(buildSite({ output, data: JSON.parse(fs.readFileSync(input, 'utf8')) })); }
  catch (error) { console.error(describeError(error)); process.exitCode = 1; }
}

module.exports = { buildSite, validateTips };
