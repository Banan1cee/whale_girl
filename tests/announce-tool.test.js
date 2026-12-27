'use strict';

/**
 * 公告发布工具（scripts/announce.js）的回归测试。
 *
 * 工具是维护者本地用的：一条命令改 announcements.json，写前校验、写后跑门禁、失败回滚。
 * 这里把「写入什么、什么时候不许写、本地预览缓存」都钉住，避免以后改工具把文件改坏。
 */
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const { main, validateFeed } = require('../scripts/announce.js');

const ROOT = path.resolve(__dirname, '..');
const SAMPLE = path.join(ROOT, 'tests', 'fixtures', 'announcements-sample.json');
const quiet = { log() {}, warn() {}, error() {} };

function withDir(run) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-announce-'));
  try {
    return run(dir);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
}


test('示例公告文件本身符合规格', () => {
  const feed = JSON.parse(fs.readFileSync(SAMPLE, 'utf8'));
  assert.deepEqual(validateFeed(feed), []);
  assert.ok(feed.announcements.length >= 2, '示例至少要有两条，覆盖不同 level/action');
});

test('重复 id、非法链接、缺正文都不写盘', () => {
  withDir((dir) => {
    const file = path.join(dir, 'announcements.json');
    assert.equal(main(['A', '正文', '--file', file, '--id', 'same'], quiet), 0);
    const before = fs.readFileSync(file, 'utf8');

    assert.equal(main(['B', '正文', '--file', file, '--id', 'same'], quiet), 1);
    assert.equal(fs.readFileSync(file, 'utf8'), before, '重复 id 不能写盘');

    assert.equal(main(['C', '正文', '--file', file, '--action', 'open_url', '--url', 'https://evil.example/x'], quiet), 1);
    assert.equal(fs.readFileSync(file, 'utf8'), before, '非白名单链接不能写盘');

    assert.equal(main(['只有标题', '--file', file], quiet), 1);
    assert.equal(fs.readFileSync(file, 'utf8'), before, '缺正文不能写盘');
  });
});

test('发布工具不会被编进启动器', () => {
  const csproj = fs.readFileSync(path.join(ROOT, 'launcher', 'WhaleLauncher.csproj'), 'utf8');
  assert.ok(!csproj.includes('announce.js'), 'csproj 不能把公告工具编进 EXE');
  assert.ok(!/scripts[\\/]announce/.test(csproj), 'csproj 不能引用公告脚本');
  assert.ok(!/\.js["']/.test(csproj), 'csproj 不该编译任何 JS 文件');
});
