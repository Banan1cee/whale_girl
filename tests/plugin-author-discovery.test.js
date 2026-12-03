'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { buildSite } = require('../scripts/build-website');
const { initPromptCopy } = require('../website/author-skill');
const root = path.resolve(__dirname, '..');
const read = name => fs.readFileSync(path.join(root, name), 'utf8');
const skillPath = 'scripts/skills/whale-plugin-author';
const skillUrl = `https://github.com/Banan1cee/whale-girl-plugins/tree/main/${skillPath}`;

async function main() {
  const guide = read('docs/插件作者入门.md');
  assert.ok(guide.includes(skillPath), '作者入门缺少正式 skill 路径');
  assert.doesNotMatch(read('AGENTS.md'), /whale-plugin-author|插件任务入口/);
  assert.match(guide, /不覆盖|不要覆盖/);
  assert.match(guide, /skill-installer/);
  assert.match(guide, /只安装 skill/);
  assert.doesNotMatch(guide, /whale-plugin\/1|插件协议|npm run plugin/);
  assert.match(read('README.md'), /docs\/插件作者入门\.md/);
  assert.match(read('docs/README.zh-CN.md'), /下载官方插件作者 skill/);
  assert.match(read('launcher/WhaleLauncher.csproj'), /插件作者入门\.md.*WhaleLauncher\.PluginAuthorGuide\.md/);
  assert.match(read('launcher/Views/PluginMarketPage.xaml.cs'), /OnAuthorGuide[^\n]*ShowGuide\("PluginAuthorGuide"\)/);
  assert.match(read('launcher/Views/PluginMarketPage.xaml'), /下载插件作者 Skill/);

  const output = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-author-discovery-'));
  const latest = { tag_name: 'v4.2.1', published_at: '2026-11-28T00:00:00Z', assets: [] };
  buildSite({ root, output, data: { latest, releases: [latest], sourceCommit: 'a'.repeat(40), fetchedAt: '2026-11-30T00:00:00Z', plugins: [] } });
  const html = fs.readFileSync(path.join(output, 'plugins/index.html'), 'utf8');
  assert.ok(html.includes(skillUrl));
  assert.ok(html.indexOf('id="author-skill"') < html.indexOf('class="catalog-layout"'), '创作入口不能埋在目录底部');
  const command = 'npx skills add Banan1cee/whale-girl-plugins --skill whale-plugin-author --agent codex --global';
  assert.ok(guide.includes(command), '入门与官网必须提供相同安装命令');
  assert.match(html, /id="author-skill-command"/);
  const commandMarkup = command.split(' ').map(token => `<span>${token}</span>`).join(' ');
  assert.ok(html.includes(`<code>${commandMarkup}</code>`), '命令参数必须完整且顺序一致');
  assert.match(html, /Node\.js 22\.20\.0/);
  assert.match(html, /同名.*备份/);
  assert.doesNotMatch(html, /author-skill-prompt|安装与制作提示词|填写你的需求/);
  assert.match(html, /aria-live="polite"/);
  assert.match(html, /复制安装命令/);
  const css = fs.readFileSync(path.join(output, 'pages.css'), 'utf8');
  assert.match(css, /\.author-skill\{[^}]*grid-template-columns:repeat\(2,minmax\(0,1fr\)\)/);
  assert.match(css, /\.author-skill\{[^}]*align-items:start[^}]*padding-block:18px/);
  assert.match(html, /编码 AI/);
  assert.match(html, /不是鲸鲸插件|不是安装到鲸鲸/);
  assert.ok(fs.existsSync(path.join(output, 'author-skill.js')));

  for (const mode of ['success', 'denied', 'unavailable']) {
    let handler, copied, focused = false;
    const status = { textContent: '' };
    const prompt = { textContent: command };
    const button = { hidden: true, disabled: false, dataset: { copyPrompt: 'author-skill-command' },
      closest: () => ({ querySelector: () => status }),
      addEventListener: (event, fn) => { assert.equal(event, 'click'); handler = fn; } };
    const selection = { removeAllRanges() {}, addRange() { focused = true; } };
    const document = { querySelectorAll: () => [button], getElementById: () => prompt,
      createRange: () => ({ selectNodeContents: node => assert.equal(node, prompt) }),
      defaultView: { getSelection: () => selection } };
    const navigator = mode === 'unavailable' ? {} : { clipboard: { writeText: async text => {
      if (mode === 'denied') throw new Error('Permission denied');
      copied = text;
    } } };
    initPromptCopy(document, navigator);
    assert.equal(button.hidden, false);
    await handler();
    assert.equal(button.disabled, false);
    if (mode === 'success') { assert.equal(copied, prompt.textContent); assert.match(status.textContent, /已复制.*终端/); assert.doesNotMatch(status.textContent, /编码 AI|需求/); }
    else { assert.equal(copied, undefined); assert.equal(focused, true); assert.match(status.textContent, /手动复制/); assert.doesNotMatch(status.textContent, /已复制/); }
  }
  console.log('plugin author discovery: official entry, matching install command, compact aligned columns and command copy/fallback passed');
  console.log('Generated acceptance site:', output);
}
main().catch(error => { console.error(error); process.exitCode = 1; });
