'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { buildSite } = require('../scripts/build-website');
const { validateSupport } = require('../scripts/website-support');

const root = path.resolve(__dirname, '..');
const support = JSON.parse(fs.readFileSync(path.join(root, 'website/content/support.json'), 'utf8'));
const latest = { tag_name: 'v4.1.0', name: '正式版本', published_at: '2026-11-12T00:00:00Z', draft: false, prerelease: false, body: '## 改进\n- 示例发行说明', assets: [] };
const data = { latest, releases: [latest], sourceCommit: 'a'.repeat(40), fetchedAt: '2026-11-14T00:00:00Z', plugins: [] };
const output = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-experience-'));
try {
  validateSupport(support, path.join(root, 'website'));
  const extra = { id: 'example-support', name: '示例渠道', type: 'link', url: 'https://example.com/support', description: '测试配置，不发布', button: '前往支持', enabled: true, order: 1 };
  assert.throws(() => validateSupport({ ...support, channels: [...support.channels, { ...extra, url: 'javascript:alert(1)' }] }, path.join(root, 'website')), /链接/);
  assert.throws(() => validateSupport({ ...support, channels: [...support.channels, { ...extra, type: 'qrcode', image: '../private.png' }] }, path.join(root, 'website')), /二维码/);
  assert.throws(() => validateSupport({ ...support, channels: [...support.channels, { ...extra, type: 'qrcode', image: 'images/support/missing.png' }] }, path.join(root, 'website')), /二维码/);
  assert.throws(() => validateSupport({ ...support, channels: [...support.channels, { ...extra, id: 'afdian' }] }, path.join(root, 'website')), /重复/);
  assert.throws(() => buildSite({ root, output, data, support, tips: { updatedAt: '2026-11-14', entries: [
    { id: 'tip-demo', date: '2026-11-13', amountMinor: 100, currency: 'CNY', consent: false, channel: 'unknown-channel' },
  ] } }), /渠道/);
} finally {
  fs.rmSync(output, { recursive: true, force: true });
}
