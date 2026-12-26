'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const root = path.resolve(__dirname, '..');
const css = fs.readFileSync(path.join(root, 'website/polish.css'), 'utf8');
const home = fs.readFileSync(path.join(root, 'website/index.html'), 'utf8');

function luminance(hex) {
  const rgb = hex.match(/[a-f0-9]{2}/gi).map(value => parseInt(value, 16) / 255)
    .map(value => value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4);
  return rgb[0] * 0.2126 + rgb[1] * 0.7152 + rgb[2] * 0.0722;
}
function contrast(a, b) {
  const values = [luminance(a), luminance(b)].sort((x, y) => y - x);
  return (values[0] + 0.05) / (values[1] + 0.05);
}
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
const welcome = home.match(/<section class="welcome"[\s\S]*?<\/section>/)[0];
assert.match(welcome, /href="\.\/downloads\/"/, '首屏直达下载中心');
assert.match(welcome, /href="\.\/guide\/#install"/, '首屏直达安装教程');
const mobilePhoto = 'images/whale-summer-mobile.jpg';
const mobileBytes = fs.readFileSync(path.join(root, 'website', mobilePhoto));
assert.ok(mobileBytes.readUInt16BE(0) === 0xffd8 && mobileBytes.length < 90 * 1024);
console.log('website polish: theme contrast, download and guide links, mobile image passed');
