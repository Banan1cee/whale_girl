'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { releaseNotes, popupSummary } = require('../scripts/release-notes');
const { execFileSync } = require('node:child_process');
const path = require('node:path');
const fs = require('node:fs');
const installGuidance = '\n\n### 安装说明\n\n精简升级包（文件名含 `-slim`）仅供启动器内检查更新时使用；手动下载、首次安装、迁移或修复请使用完整安装包。';

test('当前 Windows 发版的真实弹窗摘要和详细说明均可生成', () => {
  const changelog = require('node:fs').readFileSync(
    require('node:path').join(__dirname, '../docs/CHANGELOG.md'), 'utf8');
  const { version } = require('../package.json');
  assert.ok(popupSummary(changelog, version));
  assert.ok(releaseNotes(changelog, version));
});

test('Windows 发布文案只维护一份，文件名随版本变更', () => {
  const copies = fs.readdirSync(path.join(__dirname, '../scripts/release-copy')).filter(name => name.endsWith('.md'));
  assert.equal(copies.length, 1);
  assert.match(copies[0], /^windows-v\d+\.\d+\.\d+(?:\.\d+)?\.md$/);
});

test('4.10 元旦留言只进弹窗，横幅与官网只进对应的 GitHub 发布页', () => {
  const preview = (...args) => execFileSync(process.execPath,
    [path.join(__dirname, '../scripts/release-notes.js'), ...args], { encoding: 'utf8' }).trimEnd();
  const greeting = '哎嘿，元旦大礼包到了，喜欢鲸鲸给你带来的全新功能么？快来体验吧！';
  assert.equal(preview('4.10.0', '--summary'), greeting);
  const details = preview('4.10.0');
  assert.ok(!details.includes(greeting));
  assert.doesNotMatch(details, /release-4\.10\.webp|鲸鲸官网/);
  const site = 'https://' + require('node:fs').readFileSync(path.join(__dirname, '../website/CNAME'), 'utf8').trim() + '/';
  const image = 'https://raw.githubusercontent.com/Banan1cee/whale_girl/windows-v4.10.0/website/images/release-4.10.webp';
  const page = preview('v4.10.0', '--github');
  assert.ok(page.startsWith('[![鲸鲸新版本 4.10](' + image + ')](' + site + ')\n\n[鲸鲸官网](' + site + ')\n\n'));
  if (fs.existsSync(path.join(__dirname, '../scripts/release-copy/windows-v4.10.0.md'))) {
    assert.match(page, /新年快乐！[\s\S]*详细更新[\s\S]*立即更新[\s\S]*#### 微信连接与发送[\s\S]*#### 插件与授权/);
    assert.doesNotMatch(page, /host_call_failed|升级前请先备份数据/);
  }
  assert.doesNotMatch(page, /元旦大礼包到了|「自动」和「后台严格」模式只发文字/);
  for (const text of ['host_call_failed', 'WilliamsSum', 'paperlark', 'SDK 1.1', '4 到 32 路']) {
    assert.ok(details.includes(text), text);
  }
  assert.equal(page.slice(page.lastIndexOf('### 安装说明')), details.slice(details.lastIndexOf('### 安装说明')));
  assert.equal(preview('4.9.3', '--github'), preview('4.9.3'));
});

test('更新说明只来自指定版本，不混入未发布或其他版本', () => {
  const changelog = '# 更新记录\n\n## 未发布\n\n尚未发布\n\n## 4.0.6\n\n### 修复\n\n- 修复编码切换。\n- 支持私聊记忆清理。\n\n## 4.0.5\n\n旧版内容\n';
  const notes = releaseNotes(changelog, 'v4.0.6');
  assert.match(notes, /修复编码切换/);
  assert.match(notes, /私聊记忆清理/);
  assert.doesNotMatch(notes, /尚未发布|旧版内容/);
  assert.match(notes, /精简升级包（文件名含 `-slim`）仅供启动器内检查更新时使用；手动下载、首次安装、迁移或修复请使用完整安装包。/);
});

test('最后一个版本支持 CRLF 和没有结尾换行；缺失版本不能伪造说明', () => {
  assert.match(releaseNotes('## 4.0.5\r\n\r\n- 修复安装问题。', '4.0.5'), /^- 修复安装问题。\n\n### 安装说明/);
  assert.throws(() => releaseNotes('## 4.0.5\n\n- 旧版本', '4.0.6'), /没有找到/);
});

test('已发布标记不会混进更新说明', () => {
  const changelog = '## 4.0.8\n\n> 已发布（GitHub Releases）\n\n### 更新弹窗摘要\n\n- 已发布版本\n\n### 修复\n\n- 修复残留进程。\n';
  assert.equal(releaseNotes(changelog, '4.0.8'), '### 修复\n\n- 修复残留进程。' + installGuidance);
  assert.equal(popupSummary(changelog, '4.0.8'), '- 已发布版本');
});

test('中间版本与待发布标记也不会混进更新说明', () => {
  const changelog = '## 4.0.4\n\n> 未单独发布，随 4.0.5 发布\n\n### 改进\n\n- 中间版本内容。\n\n'
    + '## 4.0.9\n\n> 未发布（下一版）\n\n- 下一版内容。\n';
  assert.equal(releaseNotes(changelog, '4.0.4'), '### 改进\n\n- 中间版本内容。' + installGuidance);
  assert.equal(releaseNotes(changelog, '4.0.9'), '- 下一版内容。' + installGuidance);
});

test('弹窗只取指定版本的短摘要，完整发版说明保留技术细节', () => {
  const changelog = '## 4.0.9\n\n### 更新弹窗摘要\n\n- 下个版本\n\n'
    + '## 4.0.8\r\n\r\n### 更新弹窗摘要\r\n\r\n- 新增预设表情包。\r\n- 修复微信回复乱码。\r\n'
    + '\r\n### 详细修复\r\n\r\n- 修正输入框回读判断。\r\n';
  assert.equal(popupSummary(changelog, 'v4.0.8'), '- 新增预设表情包。\n- 修复微信回复乱码。');
  assert.equal(releaseNotes(changelog, '4.0.8'), '### 详细修复\r\n\r\n- 修正输入框回读判断。' + installGuidance);
});

test('弹窗摘要缺失或过长时不把完整版塞进更新清单', () => {
  const heading = '## 4.0.8\n\n### 更新弹窗摘要\n\n';
  assert.equal(popupSummary('## 4.0.8\n\n- 只有详细说明', '4.0.8'), '鲸鲸 4.0.8 可更新。');
  assert.throws(() => popupSummary(heading + '- 一\n- 二\n- 三\n- 四\n- 五\n- 六', '4.0.8'), /1～5 条/);
  assert.throws(() => popupSummary(heading + '- ' + '字'.repeat(16), '4.0.8'), /15 个字符/);
  assert.equal(popupSummary(heading + '- ' + '字'.repeat(15), '4.0.8').length, 17);
  assert.equal(popupSummary(heading + '- 一\n- 二\n- 三\n- 四\n- 五', '4.0.8').split('\n').length, 5);
});

const { syncStatus, checkRelease } = require('../scripts/release-notes');
const changes = [
  '# 更新记录', '', '## 4.8.0', '', '### 更新弹窗留言', '',
  '鲸鲸来啦！这一次，可以把喜欢的句子留给我。', '',
  '### 新增', '', '- 知识库', '', '### 修复', '', '- 修好重复发送', '',
  '## 4.7.1', '> 未发布', '', '### 更新弹窗摘要', '', '- 旧留言', '',
  '### 修复', '', '- 修好重复发送', '- 修好联系人选择', '',
  '### 开发记录', '', '- 调试过程', '', '## 4.7.0', '> 未发布', '',
  '### 新增', '', '- 评论助手', '', '## 4.6.4.1', '> 已发布（GitHub Releases）', '',
  '### 修复', '', '- 上一正式版', '',
].join('\n');

test('自定义留言保留原句，跨版本详情只汇总同一发布范围，合并分类并去重', () => {
  assert.equal(popupSummary(changes, '4.8.0'), '鲸鲸来啦！这一次，可以把喜欢的句子留给我。');
  const expected = '### 新增\n\n- 知识库\n- 评论助手\n\n### 修复\n\n- 修好重复发送\n- 修好联系人选择' + installGuidance;
  assert.equal(releaseNotes(changes, '4.8.0'), expected);
  const released = syncStatus(changes, '4.8.0');
  assert.equal(releaseNotes(released, '4.8.0'), expected);
  assert.doesNotMatch(releaseNotes(released, '4.7.1'), /评论助手|鲸鲸来啦/);
});

test('发布前不猜测归属，回写正式版后一次更新所有中间版本，重复操作不改变正文', () => {
  const draft = changes.replaceAll('\n', '\r\n');
  assert.equal(syncStatus(draft, '4.6.4.1'), draft);
  const result = syncStatus(draft, '4.8.0');
  assert.match(result, /## 4\.8\.0\r\n> 已发布（GitHub Releases）/);
  assert.equal(result.split('> 未单独发布，随 4.8.0 发布').length, 3);
  assert.equal(result.split('## 4.6.4.1')[1], draft.split('## 4.6.4.1')[1]);
  assert.equal(syncStatus(result, '4.8.0'), result);
  assert.throws(() => syncStatus(result, '4.6.4.1'), /回退|已发布/);
  assert.throws(() => syncStatus(draft, '4.9.0'), /找不到|没有找到/);
});

test('中途发版只更新已覆盖的版本，后续开发仍以刚发布的版本为界', () => {
  const result = syncStatus(changes, '4.7.1');
  assert.match(result, /## 4\.7\.0\n> 未单独发布，随 4\.7\.1 发布/);
  assert.ok(result.startsWith(changes.split('## 4.7.1')[0]));
  assert.doesNotMatch(releaseNotes(result, '4.8.0'), /评论助手|联系人选择/);
  assert.match(releaseNotes(result, '4.7.1'), /评论助手/);
});

test('阻止误标状态、重复留言、空留言和没有真实说明的版本', () => {
  assert.throws(() => checkRelease(changes.replace('> 未发布', '> 未单独发布，随 4.7.1 发布'), '4.8.0', '4.6.4.1'), /状态/);
  assert.throws(() => popupSummary(changes.replace('### 新增', '### 更新弹窗摘要\n- 旧格式\n### 新增'), '4.8.0'), /重复|只能/);
  assert.throws(() => popupSummary('## 4.8.0\n### 更新弹窗留言\n\n### 修复\n- 修复', '4.8.0'), /留言/);
  assert.throws(() => releaseNotes('## 4.8.0\n### 更新弹窗留言\n你好', '4.8.0'), /详细/);
});

test('没有留言时只用当前版本号，保留自定义换行，不接受不在开头的状态或重复版本', () => {
  const draft = changes.replace('### 更新弹窗留言\n\n鲸鲸来啦！这一次，可以把喜欢的句子留给我。', '');
  assert.equal(popupSummary(draft, '4.8.0'), '鲸鲸 4.8.0 可更新。');
  assert.equal(popupSummary(changes.replace('鲸鲸来啦！', '鲸鲸来啦！\n'), '4.8.0'), '鲸鲸来啦！\n这一次，可以把喜欢的句子留给我。');
  assert.throws(() => syncStatus(changes.replace('### 修复', '### 修复\n> 未发布'), '4.6.4.1'), /状态/);
  assert.throws(() => syncStatus(changes.replace('4.7.1', '4.7.0'), '4.6.4.1'), /重复/);
});

test('正式清单以品牌版本为准，禁止混用其他目标、渠道和标签', () => {
  const { publishedVersion } = require('../scripts/release-notes');
  const manifest = {latest: '4.0.0', brand_latest: '4.7.1', target: '4.7.1', tag: 'windows-v4.7.1', channel: 'stable'};
  assert.equal(publishedVersion(manifest), '4.7.1');
  for (const bad of [{target: '4.7.0'}, {tag: 'linux-v4.7.1'}, {channel: 'beta'}]) {
    assert.throws(() => publishedVersion({...manifest, ...bad}), /清单/);
  }
});

test('自检拒绝拼错的弹窗标题和用开发记录代替发布说明', () => {
  assert.throws(() => checkRelease(changes.replace('弹窗留言', '弹窗留意'), '4.8.0', '4.6.4.1'), /弹窗/);
  assert.throws(() => checkRelease(changes.replace('### 新增\n\n- 评论助手', '### 开发记录\n- 评论助手'), '4.8.0', '4.6.4.1'), /4\.7\.0/);
});
