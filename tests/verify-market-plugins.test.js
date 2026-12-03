'use strict';

// 复验脚本只做静态判定：清单能不能过当前宿主、包文件与摘要是否还在。
// 这里用临时目录造一份小目录，不联网、不解析 ZIP、不执行插件代码。
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const crypto = require('node:crypto');
const { verifyMarket, formatSummary } = require('../scripts/verify-market-plugins');

const theme = (id, extra = {}) => ({
  format: 'whale-plugin/1', level: 0, id, name: id, author: 'test', version: '1.0.0',
  minAppVersion: '4.3.0', description: '复验夹具', entry: 'theme.json', runtime: 'theme-data',
  provides: {}, calls: [], ...extra,
});

function market(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-market-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  fs.mkdirSync(path.join(root, 'packages'));
  return root;
}

function pack(root, name, body = 'zip-bytes') {
  const file = path.join(root, 'packages', name);
  fs.writeFileSync(file, body);
  return { path: `packages/${name}`, sha256: crypto.createHash('sha256').update(body).digest('hex'), bytes: Buffer.byteLength(body) };
}

function entry(manifest, record) {
  return { manifest, manifestSha256: 'a'.repeat(64), package: record, display: {} };
}

test('能过当前宿主的条目算可用，超版本的条目给出具体原因', (t) => {
  const root = market(t);
  const good = pack(root, 'good-theme-1.0.0.zip');
  const future = pack(root, 'future-theme-1.0.0.zip');
  fs.writeFileSync(path.join(root, 'index-v5.json'), JSON.stringify([
    entry(theme('good-theme'), good),
    entry(theme('future-theme', { minAppVersion: '4.9.0' }), future),
  ]));
  const report = verifyMarket(root, { appVersion: '4.3.0' });
  assert.equal(report.checked, 2);
  assert.equal(report.compatible, 1);
  assert.equal(report.incompatible.length, 1);
  assert.equal(report.incompatible[0].id, 'future-theme');
  assert.match(report.incompatible[0].reasons.join('；'), /app_version_incompatible/);
  assert.equal(report.levels['0'], 2);
});

test('包文件缺失、摘要不符、路径越界都算不可用', (t) => {
  const root = market(t);
  const stale = pack(root, 'stale-theme-1.0.0.zip');
  stale.sha256 = 'b'.repeat(64);
  const escaped = { path: '../outside.zip', sha256: 'c'.repeat(64), bytes: 3 };
  fs.writeFileSync(path.join(root, 'index-v5.json'), JSON.stringify([
    entry(theme('gone-theme'), { path: 'packages/gone-theme-1.0.0.zip', sha256: 'd'.repeat(64), bytes: 1 }),
    entry(theme('stale-theme'), stale),
    entry(theme('escaped-theme'), escaped),
    entry(theme('wrong-name'), pack(root, 'other-name-1.0.0.zip')),
  ]));
  const report = verifyMarket(root, { appVersion: '4.3.0' });
  const reasons = Object.fromEntries(report.incompatible.map((row) => [row.id, row.reasons.join('；')]));
  assert.match(reasons['gone-theme'], /包文件不存在/);
  assert.match(reasons['stale-theme'], /包摘要与目录声明不一致/);
  assert.match(reasons['escaped-theme'], /越界/);
  assert.match(reasons['wrong-name'], /包文件名应为/);
});

test('汇总文本写明条目数与失败原因，全绿时不列条目', (t) => {
  const root = market(t);
  fs.writeFileSync(path.join(root, 'index-v5.json'), JSON.stringify([
    entry(theme('good-theme'), pack(root, 'good-theme-1.0.0.zip')),
  ]));
  const report = verifyMarket(root, { appVersion: '4.3.0' });
  const summary = formatSummary(report);
  assert.match(summary, /1 个条目/);
  assert.match(summary, /全部条目都能通过当前宿主的清单校验/);

  fs.writeFileSync(path.join(root, 'index-v5.json'), JSON.stringify([
    entry(theme('future-theme', { minAppVersion: '4.9.0' }), pack(root, 'future-theme-1.0.0.zip')),
  ]));
  const failing = formatSummary(verifyMarket(root, { appVersion: '4.3.0' }));
  assert.match(failing, /future-theme@1\.0\.0/);
  assert.match(failing, /app_version_incompatible/);
});
