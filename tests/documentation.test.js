'use strict';

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = (file) => fs.readFileSync(path.join(root, file), 'utf8');

// 只遍历维护中的文档，避免读取本地数据、历史审计、第三方许可和构建目录。
const guides = ['README.md', 'AGENTS.md', 'CONTRIBUTING.md', 'bridge/README.md',
  'bridge_linux/README.md', 'assets/personas/README.md', 'installer/innosetup/README.md',
  '.github/signpath/README.md', 'scripts/market-favorites/README.md', 'tests/ipc_probe/README.md',
  'website/README.md', 'tools/remote-console/README.md', 'launcher_flutter/README.md'];
for (const example of fs.readdirSync(path.join(root, 'launcher_flutter/examples'))) {
  const file = 'launcher_flutter/examples/' + example + '/README.md';
  if (fs.existsSync(path.join(root, file))) guides.push(file);
}
for (const dir of ['docs', 'docs/linux', 'docs/docker', 'launcher_flutter/docs', '.github', '.github/ISSUE_TEMPLATE']) {
  for (const file of fs.readdirSync(path.join(root, dir))) {
    if (file.endsWith('.md') && !['BUGS.md', 'CHANGELOG.md', '桥接接口回归复盘.md'].includes(file)) guides.push(dir + '/' + file);
  }
}

test('使用及开发文档的仓内相对链接可定位', () => {
  const missing = [];
  for (const file of guides) {
    for (const [, link] of read(file).replace(/^```[\s\S]*?^```/gm, '').matchAll(/(?:\]\(|\b(?:href|src)=")<?([^\s"<>)]+)/g)) {
      if (/^(?:[a-z]+:|\/|#)/i.test(link)) continue;
      const target = path.resolve(root, path.dirname(file), decodeURIComponent(link.split(/[?#]/)[0]));
      if (!target.startsWith(root + path.sep) || !fs.existsSync(target)) missing.push(file + ' → ' + link);
    }
  }
  assert.deepEqual(missing, []);
});

test('现行指南引用的回归用例和脚本仍存在', () => {
  const missing = [];
  for (const file of guides) {
    const paths = read(file).matchAll(/(?:^|[\s`("'（])((?:launcher_flutter\/)?(?:test|tests|scripts)\/[\w./-]+\.(?:js|py|ps1|dart))\b/gm);
    for (const [, ref] of paths) {
      // 插件作者命令在单独安装的 WG-plugins Skill 中执行。
      if (ref === 'scripts/author.js' && file === 'docs/插件作者入门.md') continue;
      const name = ref.startsWith('test/') ? 'launcher_flutter/' + ref : ref;
      if (!fs.existsSync(path.join(root, name)) && !fs.existsSync(path.join(root, path.dirname(file), name))) {
        missing.push(file + ' → ' + ref);
      }
    }
  }
  assert.deepEqual(missing, []);
});

test('常用入口不写死当前安装包或源码版本', () => {
  for (const file of ['README.md', 'docs/README.en.md', 'launcher_flutter/README.md', 'docs/打包与签名.md']) {
    assert.doesNotMatch(read(file), /(?:当前(?:正式安装包|源码版本|版本)|current official installer)[^\n]{0,24}\d+\.\d+\.\d+/i, file);
  }
});

test('官网与启动器使用相同的图标', () => {
  const icon = (file) => fs.readFileSync(path.join(root, file));
  assert.ok(icon('website/images/launcher-icon.png').equals(icon('launcher_flutter/assets/branding/app.png')));
});

test('人设指南与设置表的默认值、配置范围和人设可用范围跟随实现', () => {
  const { NUMBERS } = require('../src/persona/portable');
  const { DEFAULT_CONFIG } = require('../src/infra/config');
  const { FIELDS } = require('../src/infra/configSchema');
  const persona = read('docs/人设打包与分享.md');
  const settings = read('docs/设置说明.md').split(/\r?\n/);
  for (const key of ['privateMaxChars', 'groupMaxChars', 'maxBubbles', 'historyTurns', 'groupHistoryTurns']) {
    const field = 'chat.' + key;
    const row = settings.find(line => line.startsWith('| `' + field + '` |'));
    assert.ok(row, field);
    const [, , config, editor] = row.split('|');
    const { min, max } = FIELDS[field];
    assert.ok(config.includes('`' + DEFAULT_CONFIG.chat[key] + '`'), field + ' 默认值');
    assert.ok(config.includes(min + '–' + max), field + ' 配置范围');
    const range = NUMBERS[key].join('–');
    assert.ok(editor.replace(/～/g, '–').includes(range), field + ' 人设范围');
    assert.ok(persona.includes(range), field + ' 人设指南');
  }
});
