'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const root = path.resolve(__dirname, '..');
const css = fs.readFileSync(path.join(root, 'website/polish.css'), 'utf8');
const motion = fs.readFileSync(path.join(root, 'website/site-motion.js'), 'utf8');
const home = fs.readFileSync(path.join(root, 'website/index.html'), 'utf8');
const build = fs.readFileSync(path.join(root, 'scripts/build-website.js'), 'utf8');

function luminance(hex) {
  const rgb = hex.match(/[a-f0-9]{2}/gi).map(value => parseInt(value, 16) / 255)
    .map(value => value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4);
  return rgb[0] * 0.2126 + rgb[1] * 0.7152 + rgb[2] * 0.0722;
}
function contrast(a, b) {
  const values = [luminance(a), luminance(b)].sort((x, y) => y - x);
  return (values[0] + 0.05) / (values[1] + 0.05);
}
const homeCss = fs.readFileSync(path.join(root, 'website/home.css'), 'utf8');
assert.doesNotMatch(homeCss, /--(?:bg|text|accent|button)\s*:|\.header\s+\.nav\b/, '首页必须与其他页面共用配色和导航');
for (const theme of ['light', 'dark']) {
  const block = css.match(new RegExp(':root\\[data-theme="' + theme + '"\\]\\s*\\{([^}]+)\\}'));
  assert.ok(block, theme + ' 主题应由公共样式提供');
  const colors = Object.fromEntries([...block[1].matchAll(/--([a-z-]+)\s*:\s*(#[a-f0-9]{6})/gi)].map(match => [match[1], match[2]]));
  assert.equal(colors.button, theme === 'light' ? '#3269eb' : '#9fc4ff');
  for (const background of ['bg', 'surface', 'surface-raised']) {
    for (const text of ['text', 'muted', 'accent']) assert.ok(contrast(colors[text], colors[background]) >= 4.5, theme + ' ' + text + ' on ' + background);
  }
  assert.ok(contrast(colors['button-text'], colors.button) >= 4.5);
}
assert.match(home, /data-whale-mark/);
const welcome = home.match(/<section class="welcome"[\s\S]*?<\/section>/)[0];
assert.match(welcome, /href="\.\/downloads\/"/, '首屏直达下载中心');
assert.match(welcome, /href="\.\/guide\/#install"/, '首屏直达安装教程');
assert.match(welcome, /src="\.\/images\/whale-summer\.webp"/);
assert.ok(fs.existsSync(path.join(root, 'website/images/whale-summer.webp')));
const mobilePhoto = 'images/whale-summer-mobile.jpg';
assert.ok(home.includes('rel="preload" as="image" media="(max-width: 760px)" href="./' + mobilePhoto + '"'));
assert.ok(welcome.includes('<source media="(max-width: 760px)" type="image/jpeg" srcset="./' + mobilePhoto + '"'));
const mobileBytes = fs.readFileSync(path.join(root, 'website', mobilePhoto));
assert.ok(mobileBytes.readUInt16BE(0) === 0xffd8 && mobileBytes.length < 90 * 1024);
const phoneCss = homeCss.slice(homeCss.indexOf('@media (max-width: 760px)'));
assert.match(phoneCss, /\.hero-art\.seaside\s*\{[^}]*z-index:\s*auto/);
assert.match(phoneCss, /background-image:\s*var\(--seaside-preview/);
assert.match(phoneCss, /\.seaside img\s*\{[^}]*mask-image:\s*none/);
const thanks = home.match(/<section [^>]*id="supporters"[\s\S]*?<\/section>/)[0];
assert.match(thanks, /<!-- hub:supporters -->[\s\S]*?<!-- \/hub:supporters -->/, '官网构建时填入公开致谢名单');
assert.match(thanks, /https:\/\/ifdian\.net\/a\/Banan1ce\?tab=sponsor/);
assert.doesNotMatch(build, /data-whale-mark/, '子页面不再重复输出品牌标识');
assert.match(home, /polish\.css/);
assert.match(build, /polish\.css/);
assert.match(motion, /disclosureState/);
assert.match(motion, /panelState/);
assert.match(motion, /themeReady/);
assert.doesNotMatch(motion, /observer\.unobserve/, '场景持续观察进出，不能入场后立即注销');
console.log('website polish: dark contrast, shared brand, reversible states and theme coordination passed');
