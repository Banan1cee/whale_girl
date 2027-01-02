'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { buildSite } = require('../scripts/build-website');
const root = path.resolve(__dirname, '..');
const output = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-guide-'));

try {
  const latest = { tag_name: 'v4.10.0', published_at: '2027-01-02T00:00:00Z', assets: [] };
  buildSite({ root, output, data: { latest, releases: [latest], plugins: [], sourceCommit: 'b'.repeat(40), fetchedAt: latest.published_at } });
  const read = route => fs.readFileSync(path.join(output, route, 'index.html'), 'utf8');
  const html = read('guide');
  assert.ok(html.includes('class="guide-tabs"') && html.includes('本页目录'), '分类、文章和页内目录分开');
  const dir = path.join(output, 'guide');
  const content = fs.readdirSync(dir).filter(file => file.endsWith('.html')).map(file =>
    [file, fs.readFileSync(path.join(dir, file), 'utf8')]);
  const pages = new Map();
  const targets = new Map();
  const sidebar = html.match(/<nav class="guide-nav"[\s\S]*?<\/nav>/)[0];
  assert.ok(!html.includes('data-doc="windows-changelog"'), '长篇更新记录不影响快速开始的首屏');
  for (const [file, page] of content) {
    for (const [, id, body] of page.matchAll(/<article data-doc="([^"]+)"[^>]*>([\s\S]*?)<\/article>/g)) {
      assert.ok(!pages.has(id) && sidebar.includes('data-key="' + id + '"'), id);
      assert.ok(body.includes('<h1 id="' + id + '"'), id);
      pages.set(id, body);
    }
    const ids = [...page.matchAll(/\sid="([^"]+)"/g)].map(m => m[1]);
    assert.equal(new Set(ids).size, ids.length, file);
    targets.set(file, new Set(ids));
    for (const [, src] of page.matchAll(/<img[^>]* src="([^"]+)"/g)) {
      assert.ok(!src.startsWith('http') && fs.existsSync(path.resolve(dir, src)), src);
    }
    assert.ok(!/href="https:\/\/github\.com\/[^/]+\/(?:whale_girl(?:_android)?|WG-plugins)\/(?:blob|tree)\/[^"]*\.md/.test(page), file);
  }
  for (const [file, page] of content) {
    for (const [, dest, hash] of page.matchAll(/href="(?:\.\/([^"#]*)|)(?:#([^"]+))?"/g)) {
      const path = dest === undefined ? file : dest || 'index.html';
      assert.ok(targets.has(path) && (!hash || targets.get(path).has(hash)), file + ' → ' + path + '#' + hash);
    }
  }
  const index = new Map(JSON.parse(fs.readFileSync(path.join(dir, 'search.json'), 'utf8')));
  assert.equal(index.size, pages.size);
  assert.ok(index.get('phone-control').some(([, text]) => text.includes('Tailscale')));
  assert.ok(pages.size >= 56, '使用说明与参考文档都直接提供正文');
  for (const name of ['install', 'phone-control', 'plugins', 'author-skill', 'plugin-permissions',
    'settings', 'knowledge', 'privacy', 'plugin-author', 'android-install', 'android-compat', 'windows-changelog']) {
    assert.ok(pages.has(name), name);
  }
  assert.ok(pages.get('knowledge').includes('知识库') && pages.get('knowledge').includes('<h2'));
  assert.ok(pages.get('android-compat').includes('<table>') && pages.get('android-install').includes('TalkBack'));
  assert.ok(pages.get('windows-changelog').includes('4.10.0'));
  assert.ok(pages.get('plugins').includes('href="./plugin-install.html"'));
  assert.ok(read('').includes('href="./guide/privacy.html"'));
  assert.ok(read('downloads').includes('href="../guide/android-install.html"'));
  assert.ok(read('downloads/v4.10.0').includes('href="../../guide/download-check.html"'));
  assert.ok(!/href="https:\/\/github\.com\/Banan1cee\/whale_girl(?:_android)?\/(?:blob|tree)\/[^"]*(?:\.md|\/docs")/.test(html));
  assert.ok(pages.get('linux').includes('id="linux--docker-upgrade"'));
  assert.ok(pages.get('japanese').includes('href="./linux.html#linux--docker-upgrade"'));
  assert.ok(!pages.get('android-readme').includes('&lt;div') && !pages.get('japanese').includes('&lt;br'));
  assert.equal((pages.get('android-readme').match(/>鲸鲸 Android<\//g) || []).length, 1);
  assert.ok(pages.get('android-readme').includes('Banan1cee/whale_girl_android/releases/download/v0.8.1/WhaleGirl-0.8.1.apk'));
  assert.ok(html.includes('复制 Markdown') && html.includes('aria-keyshortcuts="Control+k Meta+k"'));
  const { markdown, slug } = require('../scripts/website-guide/markdown');
  assert.equal(slug('请求 <model>'), '请求-model');
  assert.match(slug('参数 <字段> 与 "别名"'), /^[\p{L}\p{M}\p{N}_-]+$/u);
  const annotated = markdown('正文\n<!--\n内部备注\n-->\n\n<!--省略-->保留\n\n```html\n<!--示例-->\n```', 'sample', () => '');
  assert.doesNotMatch(annotated, /内部备注|省略/);
  assert.ok(annotated.includes('保留') && annotated.includes('&lt;!--示例--&gt;'));
  const result = markdown('## 标题\n## 标题\n\n<script>test()</script>\n\n[外链](javascript:alert) [编号](#标题)\n\n```js\n<img onerror="error()">\n```\n\n|甲|乙|\n|---|---|\n|一|`x|y`|\n\n> 正文\n>\n> 结尾', 'sample', () => '');
  assert.ok(result.includes('id="sample--标题"') && result.includes('id="sample--标题-1"'));
  assert.ok(result.includes('href="#sample--标题"'));
  assert.ok(result.includes('&lt;img') && !/<script|<img|href="javascript:/.test(result));
  assert.ok(result.includes('<table>') && result.includes('<code>x|y</code>'));
  const table = markdown('|甲|乙|丙|\n|---|---|---|\n|一||a\\|b|', 'sample', () => '');
  assert.ok(table.includes('<td>一</td><td></td><td>a|b</td>'));
  assert.equal(result.match(/<blockquote>/g)?.length, 1);
  console.log('教程文档：站内阅读、文章目录、深链接、表格、代码及转义通过');
} finally {
  fs.rmSync(output, { recursive: true, force: true });
}
