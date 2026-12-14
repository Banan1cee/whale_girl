'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.resolve(__dirname, '..');
const read = (rel) => fs.readFileSync(path.join(ROOT, rel), 'utf8').replace(/^\uFEFF/, '');

test('启动器和官网不再包含 Star 入口或提示', () => {
  const files = [
    'launcher/MainWindow.xaml',
    'launcher/MainWindow.xaml.cs',
    'launcher/Views/StatusPage.xaml',
    'launcher/Views/StatusPage.xaml.cs',
    'scripts/build-website.js',
    'website/site.js',
    'website/polish.css',
    'website/README.md',
  ];
  const pattern = /StarPrompt|StarStrip|BtnStar|OnOpenStar|OnStarDismiss|OnStarGo|star-prompt|github-stars|github-button|去点 Star|点个 Star|送我们一颗小星星|无需 Star 也能下载/;
  for (const file of files) assert.doesNotMatch(read(file), pattern, file);
  assert.equal(fs.existsSync(path.join(ROOT, 'launcher/StarPrompt.cs')), false);
  assert.equal(fs.existsSync(path.join(ROOT, 'tests/launcher/StarPromptChecks/Program.cs')), false);
  assert.equal(fs.existsSync(path.join(ROOT, 'tests/launcher/StarPromptChecks/StarPromptChecks.csproj')), false);
  const plan = JSON.parse(read('scripts/test-tasks.json'));
  assert.equal(plan.tasks.some((item) => item.id === 'launcher-star-prompt-checks'), false);
});
