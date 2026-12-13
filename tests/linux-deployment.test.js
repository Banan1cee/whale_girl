'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(ROOT, relative), 'utf8');

test('systemd service is single-process, private, and restart bounded', () => {
  const unit = read('linux/systemd/whale-girl.service.in');
  assert.match(unit, /ExecStart=.*bridge_linux\.supervisor/);
  assert.match(unit, /NoNewPrivileges=yes/);
  assert.match(unit, /PrivateTmp=yes/);
  assert.match(unit, /StartLimitBurst=3/);
  assert.match(unit, /UMask=0077/);
});

test('Docker images require pinned WeChat package hashes', () => {
  for (const file of [
    'installer/linux/docker/Dockerfile.headless',
    'installer/linux/docker/Dockerfile.browser',
  ]) {
    const text = read(file);
    assert.match(text, /WECHAT_DEB_SHA256/);
    assert.match(text, /sha256sum -c -/);
    assert.doesNotMatch(text, /curl[^\n]*\|\s*sh/);
  }
});

test('Compose publishes management and desktop ports on loopback only', () => {
  for (const file of [
    'installer/linux/docker/docker-compose.headless.yml',
    'installer/linux/docker/docker-compose.browser.yml',
  ]) {
    const text = read(file);
    assert.match(text, /127\.0\.0\.1:/);
    assert.doesNotMatch(text, /-\s*"[0-9]+:[0-9]+"/);
  }
});

test('Selkies attaches to the supervisor display instead of creating another session', () => {
  const start = read('installer/linux/selkies/start.sh');
  assert.match(start, /DISPLAY/);
  assert.doesNotMatch(start, /^\s*Xvfb\b/m);
  assert.match(start, /SELKIES_ENABLE_BASIC_AUTH=true/);
});

test('all feature parity entries expose separate code and certification statuses', () => {
  const parity = JSON.parse(read('linux/feature-parity.json'));
  const allowed = new Set(Object.keys(parity.statusDefinitions));
  for (const feature of parity.features) {
    assert.ok(allowed.has(feature.linux), feature.id);
    assert.ok(allowed.has(feature.code), feature.id);
  }
});
