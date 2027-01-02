'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { buildSite, validateTips } = require('../scripts/build-website');
const { releaseBanner } = require('../scripts/platform-releases');
const { collectPages } = require('../scripts/fetch-website-data');
const { syncSupporters } = require('../scripts/website-supporters');

const root = path.join(__dirname, '..');
const release = (tag, extra = {}) => ({
  tag_name: tag, name: `鲸鲸 ${tag} · 更新`, draft: false, prerelease: false,
  published_at: '2026-11-13T08:00:00Z', body: '## 修复\n- 保留所有说明。\n\n<script>alert(1)</script>',
  assets: [{ name: `whale-girl-${tag}-setup.exe`, size: 1024,
    browser_download_url: `https://github.com/Banan1cee/whale_girl/releases/download/${tag}/whale-girl-${tag}-setup.exe` }],
  ...extra,
});

async function main() {
  const profile = { ec: 200, data: { user: {
    url_slug: 'Banan1ce', user_id: 'a'.repeat(32),
    creator: { show_sponsor_list: 1, privacy_public_sponsor: 1 },
  } } };
  const previous = { syncedAt: '2026-11-12T20:00:00.000Z', names: ['上次公开昵称'] };
  const requested = [];
  const recent = { user_id: 'recent', name: '<公开昵称>', email: '不公开的字段' };
  const older = { user_id: 'older', name: '公开榜单的匿名显示名', avatar: '不公开的头像字段' };
  const synced = await syncSupporters(async url => {
    requested.push(url);
    if (url.pathname.endsWith('get-profile-by-slug')) return profile;
    const page = url.searchParams.get('page');
    return { ec: 200, data: { has_more: page === '1' ? 1 : 0, list: page === '1' ? [recent] : [older] } };
  });
  assert.equal(synced.source, 'live');
  assert.deepEqual(synced.snapshot.names, [older.name, recent.name], '从早到晚展示两页公开昵称');
  assert.deepEqual(requested.slice(1).map(url => [url.hostname, url.pathname, url.searchParams.get('page')]), [
    ['ifdian.net', '/api/creator/get-sponsors', '1'], ['ifdian.net', '/api/creator/get-sponsors', '2'],
  ]);

  const fallback = await syncSupporters(async url => {
    if (url.pathname.endsWith('get-profile-by-slug')) return profile;
    if (url.hostname === 'wgirl.zyyc.cc') return { ...previous, email: '不应带入公开快照' };
    // 页间数据变化导致重复时丢弃本轮，不发布可能漏人的名单。
    return { ec: 200, data: { has_more: 1, list: [recent] } };
  });
  assert.deepEqual(fallback, { source: 'previous', snapshot: previous });
  const disabled = await syncSupporters(async url => {
    assert.match(url.pathname, /get-profile-by-slug$/);
    return { ec: 200, data: { user: { ...profile.data.user,
      creator: { show_sponsor_list: 1, privacy_public_sponsor: 0 },
    } } };
  });
  assert.equal(disabled.source, 'live');
  assert.deepEqual(disabled.snapshot.names, [], '榜单转为不公开时不恢复旧名单');
  assert.deepEqual(await syncSupporters(async () => { throw new Error('模拟服务不可用'); }),
    { source: 'unavailable', snapshot: null });

  const { contributors, communityOnly } = require('../scripts/website-contributors');
  const record = (number, login, type = 'User') => ({ number, author: { login, __typename: type } });
  const page = (nodes, totalCount, hasNextPage = false) => ({
    data: { repository: { records: { nodes, totalCount, pageInfo: { hasNextPage } } } },
  });
  const people = contributors((owner, kind, state) => {
    assert.equal(state, kind === 'pullRequests' ? 'MERGED' : 'CLOSED');
    return owner === 'Banan1cee'
      ? [page([record(1, 'Alice')], 3, true), page([record(2, 'bot', 'Bot'), { number: 3, author: null }], 3)]
      : [page([record(1, 'alice')], 1)];
  });
  assert.deepEqual(people, [{ login: 'Alice', pullRequests: 2, issues: 2 }]);
  assert.throws(() => contributors(() => [page([], 1)]), /不完整/);
  assert.throws(() => contributors(() => [page([record(1, 'a'), record(1, 'a')], 2)]), /编号异常/);

  assert.deepEqual(communityOnly([{ login: 'NOW' }, { login: 'old' }, { login: 'guest' }],
    [{ login: 'now', aliases: ['Old'] }]), [{ login: 'guest' }]);

  const pages = [];
  const collected = await collectPages(async page => {
    pages.push(page);
    return page === 1 ? Array.from({ length: 100 }, (_, i) => ({ id: i })) : [{ id: 100 }];
  });
  assert.equal(collected.length, 101, '完整读取多页，不截断为最近二十条');
  assert.deepEqual(pages, [1, 2]);

  const output = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-website-test-'));
  try {
    const latest = release('windows-v4.3.0');
    const old = release('v3.60');
    const preview = release('v4.2.0-rc.1', { prerelease: true });
    const compat = release('v4.3.0', { name: '鲸鲸 4.3.0 · 旧版启动器兼容下载' });
    const data = { latest, releases: [compat, latest, old, preview, release('v9.0.0', { draft: true })],
      fetchedAt: '2026-11-13T08:00:00Z', sourceCommit: 'a'.repeat(64), plugins: [{
        Id: 'text-counter', Name: '<测试插件>', Author: 'Banan1cee', Api: 5, Level: 2, Kind: 'plugin',
        Version: '1.0.0', MinAppVersion: '4.3.0', Description: '真实目录内容。', Sha256: 'b'.repeat(64),
        Provides: { 'tool.run@1': { mode: 'tool', scope: 'manual' } }, Calls: [], DataAccess: [],
        Download: 'https://raw.githubusercontent.com/Muzi0336/WG-plugins/main/packages/text-counter-1.0.0.zip',
        SourceIndex: 'index-v5.json',
      }] };
    buildSite({ root, output, data });
    const read = file => fs.readFileSync(path.join(output, file), 'utf8');
    const home = read('index.html');
    const initialSupport = read('support/index.html');
    const giving = initialSupport.match(/<section class="support-hero">([\s\S]*?)<\/section>/)?.[1] || '';
    assert.ok(!giving.includes('whale.svg'), '打赏区域移除鲸鱼插画');
    assert.ok(giving.includes('谢谢你，让创作继续。') && giving.includes('这份支持，是对团队投入时间、精力与创意的鼓励。'), '支持页在首屏保留原来的介绍');
    assert.match(giving, /giving-actions[\s\S]*在爱发电支持鲸鲸团队[\s\S]*通过爱发电支持团队[\s\S]*href="#public-supporters">查看打赏公示/);
    assert.ok(initialSupport.includes('名单暂未同步') && !home.includes('名单暂未同步'), '快照缺失只在支持页提示');
    assert.ok(home.includes('id="letter-title">鲸鲸回家了</h2>'));
    assert.ok(home.includes('谢谢你们这段时间的不离不弃。'));
    assert.ok(home.includes('href="https://github.com/Banan1cee/whale_girl">前往已恢复的主仓库'));
    assert.equal(fs.existsSync(path.join(output, 'supporters.json')), false);
    buildSite({ root, output, data: { ...data, supporters: { ...synced.snapshot, syncedAt: previous.syncedAt } } });
    const updatedHome = read('index.html');
    const updatedLedger = read('support/transparency/index.html');
    const supportPage = read('support/index.html');
    assert.match(supportPage, /class="support-hero"[\s\S]*id="public-supporters"[\s\S]*爱发电支持者与打赏公示[\s\S]*逐笔打赏明细待核对后公布[\s\S]*参与社区/);
    assert.match(supportPage, /谢谢你们，陪鲸鲸一起长大。感谢每一位在爱发电支持鲸鲸的朋友，也谢谢选择匿名的你。/);
    assert.doesNotMatch(supportPage, /class="supporter-more"|href="[^"]*transparency\//);
    assert.match(supportPage, /2 位公开支持者/);
    assert.match(supportPage, /<ol [^>]*从早到晚[^>]*><li>公开榜单的匿名显示名<\/li><li>&lt;公开昵称&gt;<\/li><\/ol>/);
    assert.match(supportPage, /datetime="2026-11-12T20:00:00\.000Z">[^<]*04:00<\/time>（北京时间）/);
    assert.match(supportPage, /https:\/\/ifdian\.net\/a\/Banan1ce\?tab=sponsor/);
    assert.doesNotMatch(supportPage, /不公开的字段|不公开的头像字段/);
    for (const page of [updatedHome, updatedLedger]) {
      assert.ok(!/support-pages|公开榜单的匿名显示名|&lt;公开昵称&gt;|最近同步于/.test(page), '首页和公示页不再重复名单');
    }
    assert.match(updatedLedger, /http-equiv="refresh" content="0;url=\.\.\/#public-supporters"/);
    assert.doesNotMatch(read('sitemap.xml'), /support\/transparency/);
    assert.doesNotMatch(supportPage, /暂未公布|<table|filter-status/);
    assert.deepEqual(JSON.parse(read('supporters.json')), { syncedAt: previous.syncedAt, names: [older.name, recent.name] });
    const names = Array.from({ length: 25 }, (_, i) => '昵称' + i);
    buildSite({ root, output, data: { ...data, supporters: { names, syncedAt: previous.syncedAt } } });
    const unified = read('support/index.html').match(/<section [^>]*id="public-supporters"[\s\S]*?<\/section>/)?.[0] || '';
    assert.match(unified, /<details class="supporter-more"><summary>[\s\S]*查看全部[\s\S]*收起[\s\S]*<ol start="3"/);
    assert.deepEqual([...unified.matchAll(/<li>(昵称\d+)<\/li>/g)].map(match => match[1]), names, '预览和剩余名单按原顺序完整展示，不重复');
    assert.ok(!read('index.html').includes('昵称0'), '不在首页放名单');
    buildSite({ root, output, data: { ...data, supporters: { names: [], syncedAt: previous.syncedAt } } });
    assert.match(read('support/index.html'), /当前没有公开的支持者名单/);
    buildSite({ root, output, data });
    assert.equal(fs.existsSync(path.join(output, 'supporters.json')), false, '输出复用时移除旧快照');
    const latestPage = read('downloads/windows-v4.3.0/index.html');
    assert.match(home, /class="release-version">4\.3\.0/);
    assert.match(latestPage, /github\.com\/Banan1cee\/whale_girl\/releases\/download\/windows-v4\.3\.0\//);
    const archive = read('downloads/index.html');
    assert.ok(home.includes('href="./downloads/#android"'));
    assert.ok(!archive.includes('href="./v4.3.0/"'), '同版兼容下载不重复占用历史列表');
    assert.ok(archive.includes('href="./windows-v4.3.0/"'));
    assert.ok(archive.includes('<details id="android" class="android-download"><summary>'));
    assert.ok(archive.includes('下载 APK</span></summary>'));
    assert.ok(archive.includes('仍在测试阶段，尚非正式版'));
    assert.ok(archive.includes('同时长按音量＋和音量－约 3 秒'));
    for (const suffix of ['.apk', '-arm64-v8a.apk']) {
      assert.ok(archive.includes('https://github.com/Banan1cee/whale_girl_android/releases/download/v0.8.1/WhaleGirl-0.8.1' + suffix + '"'));
    }
    const oldPage = read('downloads/v3.60/index.html');
    assert.match(read('sitemap.xml'), /<loc>https:\/\/wgirl\.zyyc\.cc\/guide\/<\/loc>/);
    assert.equal(read('CNAME').trim(), 'wgirl.zyyc.cc');
    assert.match(home, /rel="canonical" href="https:\/\/wgirl\.zyyc\.cc\/"/);
    assert.match(archive, /\.\/v3\.60\//);
    assert.match(archive, /预览版/);
    assert.doesNotMatch(archive, /v9\.0\.0/);
    assert.match(oldPage, /releases\/download\/v3\.60\/whale-girl-v3\.60-setup\.exe/);
    assert.doesNotMatch(oldPage, /releases\/latest|<script>alert/);
    assert.match(oldPage, /&lt;script&gt;/, '发行说明按文本安全展示');
    assert.match(read('plugins/text-counter/index.html'), /&lt;测试插件&gt;/);
    assert.doesNotMatch(read('support/index.html'), /<table|filter-status/);
    assert.doesNotMatch(read('support/index.html'), /累计打赏[^<]*0/);
    const guide = read('guide/index.html');
    const market = read('plugins/index.html');
    const sidebar = market.match(/<aside class="catalog-sidebar">[\s\S]*?<\/aside>/)?.[0] || '';
    for (const page of [home, guide, market, read('plugins/text-counter/index.html')]) {
      assert.ok(page.indexOf('<style>@view-transition') >= 0 && page.indexOf('<style>@view-transition') < page.indexOf('<script'), '首个脚本前启用跨文档过渡');
      assert.ok(page.includes('>教程文档</a>'));
      assert.ok(!page.includes('>使用教程</a>'));
    }
    assert.ok(guide.includes('<h1 id="install" tabindex="-1">下载与安装</h1>'));
    for (const id of ['plugins', 'plugin-permissions', 'plugin-verification', 'author-skill', 'plugin-submit']) {
      assert.ok(sidebar.includes('href="../guide/#' + id + '"'), id);
      assert.ok(guide.includes('id="' + id + '"') && guide.includes('href="#' + id + '"'), id);
    }
    assert.doesNotMatch(market, /先看清，再安装|你的创意，也可以在这里|模拟测试和数字签名/);
    assert.match(guide, /模拟测试和数字签名/);
    assert.match(guide, /Get-FileHash -Algorithm SHA256/);
    assert.ok(guide.includes('/tree/' + data.sourceCommit));
    const toc = guide.match(/<nav class="guide-nav"[\s\S]*?<\/nav>/)?.[0] || '';
    const pages = [...toc.matchAll(/data-key="([\w-]+)"/g)].map(m => m[1]);
    for (const id of ['market-rules', 'plugin-risk', 'knowledge', 'themes', 'privacy', 'plans', 'audits', 'third-party', 'recovery']) {
      assert.ok(pages.includes(id), id);
    }
    assert.ok(guide.includes('id="voice-send"'));
    for (const id of pages) assert.ok(guide.includes('data-doc="' + id + '"') || read('guide/' + id + '.html').includes('data-doc="' + id + '"'));
    assert.match(guide, /type="search"/);
    const team = read('team/index.html');
    const activity = JSON.parse(read('content/contributors.json'));
    for (const person of activity) {
      const profile = `href="https://github.com/${person.login}"`;
      assert.equal(team.split(profile).length, 2, `${person.login} 的主页只展示一次`);
    }
    assert.doesNotMatch(team.slice(team.indexOf('致谢与贡献者')).split('<ul class="contributor-list">')[0], /whale_girl|仓库/);
    assert.doesNotMatch(team, /已关闭 Issue|已合并 PR/);
    assert.match(team, /反馈微信消息无法发送/);
    assert.match(team, /语音发送支持 DeepSeek TTS/);
    assert.ok(home.includes('class="repo-star" href="https://github.com/Banan1cee/whale_girl"'));
    assert.ok(!home.includes('class="star-count"'), '没有 Star 数据时仍保留仓库入口');
    assert.ok(home.includes('--seaside-preview:url(data:image/jpeg;base64,'));
    for (const page of [home, team]) {
      assert.ok(page.includes('href="https://github.com/Banan1cee"') && page.includes('@Banan1cee'));
      assert.ok(!page.includes('images/team/Banan1cee.png'));
      assert.equal((page.match(/srcset="data:image\/webp;base64,/g) || []).length, 3);
    }
    for (const page of [home, team]) {
      const cards = [...page.matchAll(/<article class="person-card[^"]*"[\s\S]*?<\/article>/g)].map(m => m[0]);
      assert.equal(cards.length, 4);
      assert.ok(cards[0].includes('高晨阳') && cards[0].includes('创始人'));
      assert.ok(cards[1].includes('Muzi') && cards[1].includes('@Muzi0336'));
      assert.ok(cards[2].includes('xmuzhou') && cards[2].includes('@paperlark'));
      assert.ok(cards[3].includes('WilliamsSum') && cards[3].includes('微信桥接'));
      assert.doesNotMatch(cards[3], /<blockquote>|undefined/);
      assert.doesNotMatch(page, /三位开发者|三人共同/);
    }
    const members = JSON.parse(read('content/team.json')).members;
    for (const member of members.filter(item => item.message)) {
      assert.ok(team.includes('>个人寄语</span>' + member.message + '</blockquote>'), member.login);
    }
    assert.equal((team.match(/class="message-label"/g) || []).length, 3);
    assert.ok(home.includes('href="./team/">听听我们的寄语'));
    assert.match(team, /按加入时间先后排列/);
    assert.doesNotMatch(team, /首要贡献者|贡献排名|主线提交|github.com\/xmuzhou/);
    const community = team.match(/<ul class="contributor-list">([\s\S]*?)<\/ul>/)[1];
    const excluded = members.flatMap(member => [member.login, ...(member.aliases || [])]);
    for (const login of excluded) {
      assert.ok(!community.includes('github.com/' + login + '"'), login);
      assert.ok(!activity.some(person => person.login.toLowerCase() === login.toLowerCase()), login);
    }
    assert.equal((community.match(/<li>/g) || []).length, activity.length);
    assert.ok(team.includes(`感谢以下 ${activity.length} 位社区贡献者`));
    assert.match(team, /Muzi0336/);
    assert.match(team, /记忆系统开发/);
    const thanks = team.indexOf('致谢与贡献者');
    assert.ok(thanks > 0 && team.indexOf('lx-1203') > thanks);
    assert.doesNotMatch(team.slice(0, thanks), /lx-1203/);

    // 每个生成页的本地资源、导航和详情链接都应可用，包含多层目录。
    function checkLinks(dir) {
      for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
        const file = path.join(dir, entry.name);
        if (entry.isDirectory()) checkLinks(file);
        else if (file.endsWith('.html')) {
          const html = fs.readFileSync(file, 'utf8');
          if (file === path.join(output, 'support/transparency/index.html')) {
            assert.match(html, /href="\.\.\/#public-supporters"/, '旧公示地址保留手动入口');
            assert.doesNotMatch(html, /<table|<ol|<script/);
            continue;
          }
          assert.ok(!/page-intro|给鲸鲸，更多可能/.test(html), file);
          assert.match(html, /<h1[ >]/);
          const header = html.match(/<header\b[\s\S]*?<\/header>/)?.[0] || '';
          const footer = html.match(/<footer class="footer wrap">[\s\S]*?<\/footer>/)?.[0] || '';
          assert.match(header, /id="theme-toggle"[\s\S]*class="repo-star" href="https:\/\/github\.com\/Banan1cee\/whale_girl"[^>]*>[^<]*GitHub[\s\S]*?<\/a>\s*<a class="button small"[^>]*>免费下载/);
          assert.equal((header.match(/aria-current="page"/g) || []).length, 1);
          assert.match(footer, /class="footer-links"[\s\S]*支持者与打赏公示[\s\S]*隐私说明[\s\S]*开源许可/);
          const thanksLink = footer.match(/href="([^"]+)#public-supporters">支持者与打赏公示/);
          assert.ok(thanksLink && path.resolve(path.dirname(file), thanksLink[1]) === path.resolve(output, 'support'), file);
          assert.doesNotMatch(footer, /class="text-link"|>GitHub/);
          for (const match of html.matchAll(/(?:href|src)="([^"#]+)"/g)) {
            const url = match[1].split('#')[0];
            if (/^(?:https?:|mailto:)/.test(url)) continue;
            const target = path.resolve(path.dirname(file), url);
            assert.ok(fs.existsSync(target), `${path.relative(output, file)}: 本地链接失效 ${url}`);
          }
        }
      }
    }
    checkLinks(output);
    buildSite({ root, output, data: { ...data, latest: { ...latest,
      body: '说明<!<!-- 内部注释 -->--><script>仅显示文本</script>',
    } } });
    const commentPage = read('downloads/windows-v4.3.0/index.html');
    assert.doesNotMatch(commentPage, /&lt;!--/, '移除注释时不拼接出新的注释起始标记');
    assert.match(commentPage, /&lt;script&gt;仅显示文本&lt;\/script&gt;/);
    const scriptPlugin = { ...data.plugins[0], Id: 'script-tool', Name: '脚本工具', Api: 5, Level: 4,
      Kind: 'plugin', MinAppVersion: '4.3.1', SourceIndex: 'index-v5.json', Calls: [], DataAccess: [],
      Download: 'https://raw.githubusercontent.com/Muzi0336/WG-plugins/main/packages/script-tool-1.0.0.zip' };
    const persona = { ...data.plugins[0], Id: 'writer', Kind: 'persona', Name: '作者人设', Api: 1,
      SourceIndex: 'index-personas.json', Level: undefined,
      Download: 'https://raw.githubusercontent.com/Muzi0336/WG-plugins/main/packages/writer-1.0.0.zip' };
    buildSite({ root, output, data: { ...data, plugins: [...data.plugins, persona, {
      ...scriptPlugin, Calls: ['message.send@1', '<调用>'], DataAccess: ['model.prompt'], License: 'MIT',
    }] } });
    const scriptPage = read('plugins/script-tool/index.html');
    const preset = read('plugins/writer/index.html');
    for (const page of [preset, scriptPage, read('plugins/text-counter/index.html')]) {
      assert.doesNotMatch(page, /metadata-panel|detail-grid|<aside/);
      assert.ok(page.includes('<dl class="plugin-facts">') && page.includes('../../guide/#plugins'));
      assert.ok(page.includes('/' + data.sourceCommit + '/packages/'), '下载锁定到目录快照');
      assert.ok(page.includes('/tree/' + data.sourceCommit + '/plugins/') && page.includes('检测记录') && page.includes('反馈问题'));
      assert.ok(page.includes('SHA-256') && page.includes('b'.repeat(64)) && page.includes('../../guide/#plugin-verification'));
    }
    assert.ok(scriptPage.includes('>MIT<') && scriptPage.includes('model.prompt') && scriptPage.includes('message.send@1'));
    assert.ok(scriptPage.includes('发送消息') && scriptPage.includes('模型提示词'));
    assert.ok(scriptPage.indexOf('发送消息') < scriptPage.indexOf('<summary>查看清单标识</summary>'));
    assert.ok(scriptPage.includes('&lt;调用&gt;') && !scriptPage.includes('<调用>'));
    assert.ok(scriptPage.includes('下载插件 ZIP') && scriptPage.indexOf('4 级插件拥有完整系统权限') < scriptPage.indexOf('下载插件 ZIP'));
    assert.ok(scriptPage.includes('../../guide/#plugin-permissions') && scriptPage.includes('/index-v5.json'));
    assert.ok(preset.includes('下载人设 ZIP') && preset.includes('预览') && preset.includes('/index-personas.json'));
    assert.doesNotMatch(preset, /- 级|授权等级|权限与数据|宿主调用|完整系统权限/);
    assert.match(scriptPage, /4 级插件拥有完整系统权限/);
    assert.match(scriptPage, /等级/);
    assert.match(scriptPage, /功能尚未正式发布/);
    assert.throws(() => buildSite({ root, output, data: { ...data, plugins: [{ ...scriptPlugin, Permissions: ['system.full'] }] } }), /旧接口/);
    assert.throws(() => buildSite({ root, output, data: { ...data, plugins: [{ ...scriptPlugin, SourceIndex: 'index-v3.json' }] } }), /清单/);
    buildSite({ root, output, data: { ...data, plugins: [{ ...scriptPlugin, MinAppVersion: '4.3.0' }] } });
    assert.match(read('plugins/index.html'), /data-kind="plugin"/);
    assert.doesNotMatch(read('plugins/script-tool/index.html'), /功能尚未正式发布/);
    buildSite({ root, output, data: { ...data, supporters: synced.snapshot }, tips: { updatedAt: '2026-11-13', entries: [
      { id: 'tip-example-a', date: '2026-11-12', amountMinor: 10, currency: 'CNY', consent: false },
      { id: 'tip-example-b', date: '2026-10-12', amountMinor: 20, currency: 'CNY', consent: true, name: '<示意昵称>', message: '<script>不可执行</script>' },
    ] } });
    const populatedTips = read('support/index.html');
    assert.match(populatedTips, /id="public-supporters"[\s\S]*公开榜单的匿名显示名[\s\S]*&lt;公开昵称&gt;[\s\S]*已核对的打赏明细/);
    assert.doesNotMatch(read('support/transparency/index.html'), /<table|公开榜单的匿名显示名/);
    assert.match(populatedTips, /<table class="tips-table">/);
    assert.match(populatedTips, /<strong>2 笔<\/strong>/);
    assert.doesNotMatch(populatedTips, /逐笔打赏明细待核对后公布/);
    assert.match(populatedTips, /¥0\.30/, '按整数分汇总，不产生浮点尾数');
    assert.match(populatedTips, /匿名支持者/);
    assert.match(populatedTips, /data-month="10"/);
    assert.match(populatedTips, /&lt;示意昵称&gt;/);
    assert.doesNotMatch(populatedTips, /<script>不可执行/);
    assert.throws(() => buildSite({ root, output, data: { ...data, plugins: [{ ...data.plugins[0], Id: '../escape' }] } }), /插件/);
    assert.throws(() => buildSite({ root, output, data: { ...data, plugins: [{ ...data.plugins[0], Download: 'javascript:alert(1)' }] } }), /下载/);
    assert.throws(() => buildSite({ root, output, data: { ...data, releases: [release('../escape')] } }), /版本/);

    const tag = 'windows-v4.10.0';
    const intro = releaseBanner(tag).markdown;
    const details = '### 新增\n\n- 支持切换主题。\n- ![外链](https://example.com/image.png)\n\n> 提醒\n>\n> 说明';
    const gift = release(tag, {
      body: (intro + details).replaceAll('\n', '\r\n'),
      assets: ['SHA256SUMS.txt', 'release-manifest.json', 'whale-girl-4.10.0-setup.exe'].map(name => ({ name, size: 1024,
        browser_download_url: 'https://github.com/Banan1cee/whale_girl/releases/download/' + tag + '/' + name })),
    });
    buildSite({ root, output, data: { ...data, latest: gift, releases: [gift, old] } });
    const featured = read('downloads/index.html').split('<details id="android"')[0].split('<div class="download-overview">')[1];
    assert.ok(featured.includes('href="' + gift.assets[2].browser_download_url + '"'), 'Windows 正式版首屏直接下载完整安装包');
    assert.ok(featured.includes('下载 Windows 安装包') && featured.includes('1.0 KiB'));
    assert.ok(featured.includes('href="./windows-v4.10.0/"') && featured.includes('更新说明与校验'));
    assert.ok(!featured.includes('SHA256SUMS.txt') && !featured.includes('release-manifest.json'));
    const page = read('downloads/windows-v4.10.0/index.html');
    assert.ok(!page.includes('<blockquote></blockquote>'));
    assert.ok(page.indexOf('下载 Windows 安装包') >= 0 && page.indexOf('下载 Windows 安装包') < page.indexOf('本页目录'));
    assert.ok(page.indexOf('本页目录') < page.indexOf('SHA256SUMS.txt'));
    assert.match(page, /<a href="\.\.\/\.\.\/" aria-label="鲸鲸官网"><img class="release-banner" src="\.\.\/\.\.\/images\/release-4\.10\.webp" alt="鲸鲸新版本 4\.10"[^>]*>.*全部发行版本/s);
    assert.ok(fs.existsSync(path.join(output, 'images/release-4.10.webp')));
    assert.doesNotMatch(page, /raw\.githubusercontent\.com|src="https:\/\/example\.com/);
    assert.match(read('index.html'), /<small>支持切换主题。<\/small>/);
    assert.doesNotMatch(read('downloads/v3.60/index.html'), /release-banner/);
    assert.equal(JSON.parse(read('updates/windows.json')).release_details, details);

    const wrong = { ...gift, assets: [
      ...gift.assets.slice(0, 2), { ...gift.assets[2], browser_download_url: gift.assets[0].browser_download_url },
    ] };
    buildSite({ root, output, data: { ...data, latest: wrong, releases: [wrong, old] } });
    const fallback = read('downloads/index.html').split('<details id="android"')[0];
    assert.ok(fallback.includes('href="./windows-v4.10.0/"') && !fallback.includes('下载 Windows 安装包'));
    assert.ok(!read('downloads/windows-v4.10.0/index.html').includes('下载 Windows 安装包'));
  } finally {
    fs.rmSync(output, { recursive: true, force: true });
  }
  assert.throws(() => validateTips({ updatedAt: null, entries: [{ amountMinor: 100 }] }), /公示/);
  assert.throws(() => validateTips({ updatedAt: '2026-11-13', entries: [
    { id: 'tip-1', date: '2026-11-12', amountMinor: 100, currency: 'CNY', name: '未同意的昵称', consent: false },
  ] }), /匿名/);
  assert.throws(() => validateTips({ updatedAt: '2026-11-13', entries: [
    { id: 'tip-1', date: '2026-11-12', amountMinor: 1.5, currency: 'CNY', consent: false },
  ] }), /金额/);
  assert.throws(() => validateTips({ updatedAt: '2026-13-01', entries: [] }), /公示/);
  assert.throws(() => validateTips({ updatedAt: '2026-11-13', entries: [
    { id: 'tip-example', date: '2026-11-12', amountMinor: 100, currency: 'CNY', consent: false, orderId: 'must-not-be-public' },
  ] }), /非公开/);
  console.log('website hub: downloads, escaping, privacy and links passed');
}
main().catch(error => { console.error(error); process.exitCode = 1; });
