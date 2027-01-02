'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { categories } = require('./catalogue');
const { escape, markdown, slug } = require('./markdown');

const sourceName = file => {
  if (!file) return '';
  if (file.startsWith('android:')) return 'android/' + file.slice(8) + '.md';
  return path.posix.join('docs', file + (file.endsWith('.txt') || file === '../LICENSE' ? '' : '.md'));
};

const articles = categories.flatMap(([category, tab, sections]) =>
  sections.flatMap(([group, items]) => items.map(([id, label, file]) =>
    ({ id, label, category, tab, group, file: sourceName(file) }))));
const byFile = new Map(articles.filter(doc => doc.file).map(doc => [doc.file, doc.id]));

// 文章互引只认目录内的目标。文档本身无权决定要复制到站点的本地文件。
function resolveLink(file, url, image, root, output, androidVersion) {
  let decoded;
  try { decoded = decodeURIComponent(url); } catch { return ''; }
  if (/[\x00-\x1f\\]/.test(decoded)) return '';
  const android = file.startsWith('android/');
  decoded = decoded.replace(/^https:\/\/github\.com\/whalegirl12\/(whale_girl(?:_android)?)(?=\/|$)/i,
    'https://github.com/Banan1cee/$1');
  const [base, hash] = decoded.split('#');
  const internal = base.match(/^https:\/\/github\.com\/Banan1cee\/(whale_girl(?:_android)?)\/(?:blob|tree)\/(?:main|v[\d.]+)\/(.+)$/i);
  if (internal) return resolveLink(internal[1].endsWith('_android') ? 'android/README.md' : 'README.md', internal[2] + (hash ? '#' + hash : ''), image, root, output, androidVersion);
  if (/^https:\/\//i.test(decoded)) {
    if (image) return '';
    if (base === 'https://github.com/Muzi0336/WG-plugins/blob/main/scripts/skills/whale-plugin-author/SKILL.md') return '#author-skill';
    if (base === 'https://github.com/Muzi0336/WG-plugins/blob/main/docs/sticker-packs.md') return '#sticker-packs';
    if (/^https:\/\/github\.com\/Banan1cee\/whale_girl_android\/releases(?:\/tag\/[^/]+)?\/?$/i.test(base)) return '../downloads/#android';
    if (/^https:\/\/github\.com\/Banan1cee\/whale_girl\/releases\/latest/i.test(base)) return '../downloads/';
    if (/^https:\/\/github\.com\/Muzi0336\/WG-plugins\/(?:blob|tree)\/main\/README\.md/i.test(base)) return '#market-rules';
    if (/^https:\/\/wgirl\.zyyc\.cc\//i.test(base)) {
      const dest = decoded.slice('https://wgirl.zyyc.cc/'.length);
      return dest.startsWith('guide/#') ? dest.slice(6) : '../' + dest;
    }
    return decoded;
  }
  if (!base || base.includes(':') || base.startsWith('/')) return '';
  const dest = android
    ? 'android/' + base.replace(/^(\.\.\/|docs\/)/, '')
    : path.posix.join(path.posix.dirname(file), base);
  if (dest.startsWith('../') || dest.startsWith('/')) return '';
  if (image) {
    if (!/^docs\/images\/(?:readme\/)?[\w.-]+\.(?:png|jpe?g|webp)$/i.test(dest)) return '';
    const source = path.join(root, dest);
    const allowed = path.join(root, 'docs', 'images') + path.sep;
    if (!fs.existsSync(source) || !fs.realpathSync(source).startsWith(allowed)) return '';
    const target = path.join(output, 'guide', 'media', path.basename(source));
    fs.copyFileSync(source, target);
    return './media/' + path.basename(source);
  }
  if (dest === 'android/LICENSE') return '#license';
  const key = byFile.get(dest);
  if (key) return '#' + key + (hash ? '--' + slug(hash) : '');
  // 未列入阅读器的开发文件按原仓库路径查看，不把不存在的文档当作站内链接。
  if (/\.md$|^docs\/|\/docs\/$/i.test(dest)) return '';
  const view = /\/$|\/[\w-]+$/.test(dest) ? 'tree' : 'blob';
  const repo = android ? 'whale_girl_android/' + view + '/v' + androidVersion + '/' : 'whale_girl/' + view + '/main/';
  return 'https://github.com/Banan1cee/' + repo + (android ? dest.slice(8) : dest);
}

function introduction(source) {
  const result = new Map();
  for (const [, key, body] of source.matchAll(/<section class="page-section" aria-labelledby="([\w-]+)">([\s\S]*?)<\/section>/g)) {
    const pieces = key === 'plugins' ? body.split(/(?=<h3 id=")/) : [body];
    for (const piece of pieces) {
      const [, id, title, text] = piece.match(/^\s*<h[23] id="([\w-]+)">([^<]+)<\/h[23]>([\s\S]*)$/);
      const content = text.replace(/<h3 id="([^"]+)">([^<]+)<\/h3>/g, '<h2 id="$1" tabindex="-1">$2</h2>');
      result.set(id, { title, body: content });
    }
  }
  return result;
}

function reference(doc, root, output, androidVersion) {
  const file = doc.file;
  const android = file.startsWith('android/');
  const source = android ? path.join(__dirname, 'android-' + androidVersion, file.slice(8)) : path.join(root, file);
  const raw = fs.readFileSync(source, 'utf8').replace(/^\uFEFF/, '');
  const heading = raw.match(/^#\s+(.+)$/m)?.[1].trim().replace(/`/g, '');
  const title = doc.category === 'releases' || doc.category === 'languages' || doc.id === 'android-changelog'
    ? doc.label : heading || doc.label;
  const notice = android ? `<p class="doc-version">Android ${escape(androidVersion)} · 公开测试版</p>`
    : doc.id.startsWith('plans') ? '<p class="doc-version">开发计划，具体功能以正式发行版本为准。</p>' : '';
  const body = file === 'LICENSE' || file.endsWith('.txt') ? '<pre class="license-text">' + escape(raw) + '</pre>'
    : markdown(raw, doc.id, (url, image) => resolveLink(file, url, image, root, output, androidVersion));
  return { title: escape(title), body: notice + body };
}

function pagesForGuide({ root, output, androidVersion, tutorial }) {
  const dir = path.join(output, 'guide');
  fs.mkdirSync(path.join(dir, 'media'), { recursive: true });
  const quick = introduction(tutorial);
  const targets = new Map();
  const index = [];
  const pages = articles.map(doc => {
    const { title, body } = doc.file ? reference(doc, root, output, androidVersion) : quick.get(doc.id);
    const html = `<article data-doc="${doc.id}" data-category="${doc.category}" aria-labelledby="${doc.id}">
      <h1 id="${doc.id}" tabindex="-1">${title}</h1>${body}
    </article>`;
    const sections = html.split(/(?=<h[123] id=")/).slice(1).map(section => {
      const [, id] = section.match(/^<h[123] id="([^"]+)"/);
      return [id, section.replace(/<[^>]+>/g, ' ').replace(/\s+/g, ' ').trim()];
    });
    index.push([doc.id, sections]);
    for (const [, key] of html.matchAll(/\sid="([^"]+)"/g)) {
      if (targets.has(key)) throw new Error('重复的教程锚点：' + key);
      targets.set(key, doc);
    }
    return { doc, html };
  });
  fs.writeFileSync(path.join(dir, 'search.json'), JSON.stringify(index));
  // JS 拦截这些相对链接，只替换阅读区。直接分享、关闭脚本和搜索引擎访问时同样有完整页面。
  function href(key, current) {
    const id = targets.has(key) ? key : key.split('--')[0];
    const dest = targets.get(id);
    if (!dest) return '';
    if (current === dest || (!dest.file && !current)) return '#' + id;
    return (dest.file ? './' + dest.id + '.html' : './') + (dest.file && id === dest.id ? '' : '#' + id);
  }
  function render(current, content) {
    const url = id => href(id, current);
    const tabs = categories.map(([id, name, groups]) =>
      `<a href="${url(groups[0][1][0][0])}" data-tab="${id}">${name}</a>`).join('');
    const links = categories.map(([id, name, groups]) =>
      `<section data-nav-group="${id}" aria-label="${name}">${groups.map(([group, items]) =>
        `<h2>${group}</h2>${items.map(([key, label]) => `<a href="${url(key)}" data-key="${key}">${label}</a>`).join('')}`).join('')}</section>`).join('');
    content = content.replace(/href="#([^"]+)"/g, (_, id) => url(id) ? `href="${url(id)}"` : '');
    return `<div class="guide-toolbar" id="documents">
    <button type="button" class="guide-open" aria-haspopup="dialog" aria-controls="guide-drawer" hidden>文档目录</button>
    <nav class="guide-tabs" aria-label="文档分类">${tabs}</nav>
    <button class="guide-search" aria-label="搜索文档" aria-keyshortcuts="Control+k Meta+k" aria-haspopup="dialog" aria-controls="guide-search-dialog" type="button" hidden>
      <svg viewBox="0 0 24 24" aria-hidden="true" stroke="currentColor" fill="none" stroke-width="2"><circle cx="10" cy="10" r="7"/><path d="m15 15 6 6"/></svg>
      <span>搜索文档</span><kbd>Ctrl K</kbd>
    </button>
  </div>
  <div class="guide-layout">
    <div class="guide-side"><nav class="guide-nav" aria-label="文档侧边栏">
      <div class="guide-links">${links}</div>
    </nav></div>
    <nav class="guide-outline" aria-label="本页目录" hidden>
      <button type="button" aria-expanded="false" aria-controls="guide-sections">本页目录</button>
      <div id="guide-sections"></div>
    </nav>
    <div class="guide-content">
      <p class="guide-status" role="status" hidden></p>
      <div class="guide-copy" hidden>
        <button type="button" data-format="markdown">
          <svg viewBox="0 0 24 24" aria-hidden="true"><rect x="8" y="8" width="13" height="13" rx="2"/><path d="M4 16a2 2 0 0 1-1-2V5a2 2 0 0 1 2-2h9a2 2 0 0 1 2 1"/></svg>
          复制 Markdown
        </button>
        <button type="button" data-format="link" aria-label="复制链接" title="复制链接">
          <svg viewBox="0 0 24 24" aria-hidden="true"><path d="m10 13 4-4m-3-2 2-2a4.95 4.95 0 0 1 7 7l-3 3a5 5 0 0 1-7 0m3 2-2 2a4.95 4.95 0 0 1-7-7l3-3a5 5 0 0 1 7 0"/></svg>
        </button>
        <span role="status" hidden></span>
      </div>
      ${content}
      <nav class="guide-pager" aria-label="相邻文章" hidden></nav>
    </div>
  </div>
  <dialog id="guide-drawer" data-slide-in aria-label="文档目录"><div class="drawer-top">教程文档<button type="button" aria-label="关闭目录">×</button></div></dialog>
  <dialog id="guide-search-dialog" aria-label="搜索文档">
    <div class="search-head"><input type="search" aria-label="搜索文档" placeholder="搜索标题或正文" autocomplete="off" autofocus><button type="button">关闭</button></div>
    <div class="guide-results" role="region" aria-label="搜索结果"></div>
    <p role="status"></p>
  </dialog>`;
  }
  const documents = pages.filter(({ doc }) => doc.file).map(({ doc, html }) =>
    ({ file: doc.id + '.html', title: doc.label, content: render(doc, html) }));
  const home = pages.filter(({ doc }) => !doc.file).map(({ html }) => html).join('\n');
  return { home: render(null, home), documents };
}

module.exports = { pagesForGuide };
