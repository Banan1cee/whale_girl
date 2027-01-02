'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { buildSite } = require('../scripts/build-website');
const { initPromptCopy } = require('../website/author-skill');
const root = path.resolve(__dirname, '..');
const skillPath = 'scripts/skills/whale-plugin-author';
const skillUrl = `https://github.com/Muzi0336/WG-plugins/tree/main/${skillPath}`;

async function main() {

  const output = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-author-discovery-'));
  try {
    await verifySite(output);
  } finally {
    fs.rmSync(output, { recursive: true, force: true });
  }
}

async function verifySite(output) {
  const latest = { tag_name: 'v4.2.1', published_at: '2026-11-28T00:00:00Z', assets: [] };
  buildSite({ root, output, data: { latest, releases: [latest], sourceCommit: 'a'.repeat(40), fetchedAt: '2026-11-30T00:00:00Z', plugins: [] } });
  const market = fs.readFileSync(path.join(output, 'plugins/index.html'), 'utf8');
  const sidebar = market.match(/<aside class="catalog-sidebar">[\s\S]*?<\/aside>/)?.[0] || '';
  const html = fs.readFileSync(path.join(output, 'guide/index.html'), 'utf8');
  assert.ok(html.includes(skillUrl));
  assert.match(html, /<h1 id="author-skill" tabindex="-1">用 AI 制作插件/);
  assert.match(sidebar, /href="\.\.\/guide\/#author-skill"/);
  assert.doesNotMatch(market, /author-skill-command|author-skill\.js|先看清，再安装|HOW IT WORKS/);
  const command = 'npx skills add Muzi0336/WG-plugins --skill whale-plugin-author --agent codex --global';
  assert.match(html, /id="author-skill-command"/);
  const commandMarkup = command.split(' ').map(token => `<span>${token}</span>`).join(' ');
  assert.ok(html.includes(`<code>${commandMarkup}</code>`), '命令参数必须完整且顺序一致');
  assert.match(html, /Node\.js 22\.20\.0/);
  assert.match(html, /同名.*备份/);
  assert.doesNotMatch(html, /author-skill-prompt|安装与制作提示词|填写你的需求/);
  assert.match(html, /aria-live="polite"/);
  assert.match(html, /复制安装命令/);
  assert.match(html, /src="\.\.\/author-skill\.js"/);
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
  console.log('plugin author discovery: official entry, matching install command, guide navigation and command copy/fallback passed');
}
main().catch(error => { console.error(error); process.exitCode = 1; });
