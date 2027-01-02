'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { compareVersions } = require('./version-policy');
const { publishedVersion, readWindowsPackagePlan } = require('./windows-packages');
const { releaseBanner } = require('./platform-releases');

const RELEASED = '> 已发布（GitHub Releases）';
const PENDING = '> 未发布';
const CATEGORIES = ['新增', '改进', '修复', '其他'];
const INSTALL_GUIDANCE = '### 安装说明\n\n精简升级包（文件名含 `-slim`）仅供启动器内检查更新时使用；手动下载、首次安装、迁移或修复请使用完整安装包。';
const FULL_GUIDANCE = '### 安装说明\n\n在启动器中点「立即更新」，启动器会自动下载并校验 Windows 完整安装包，一并更新内置运行环境。\n\n首次安装或手动更新时，请下载完整安装包（`-setup.exe`）。手动更新请选择原目录覆盖安装。';
const bundled = (version) => '> 未单独发布，随 ' + version + ' 发布';

// 保留原文位置，以便只替换状态行。非版本二级标题也要截断正文。
function entries(text) {
  const heads = [...text.matchAll(/^##[ \t]+([^\r\n]+)(?:\r?\n|$)/gm)];
  return heads.map((head, i) => {
    const start = head.index + head[0].length;
    const body = text.slice(start, heads[i + 1]?.index);
    const version = head[1].trim().match(/^v?(\d+\.\d+(?:\.\d+){0,2})$/)?.[1];
    const marker = body.match(/^(?:[ \t]*\r?\n)*(> (?:已发布（GitHub Releases）|未单独发布，随 \d+(?:\.\d+){1,3} 发布|未发布(?:（下一版）)?))[ \t]*(?:\r?\n|$)/);
    return { version, start, status: marker?.[1], length: marker?.[0].length ?? 0,
      content: body.slice(marker?.[0].length ?? 0), newline: head[0].endsWith('\r\n') ? '\r\n' : '\n' };
  });
}

function find(list, version) {
  const id = String(version).replace(/^v/, '');
  const index = list.findIndex((item) => item.version === id);
  if (index < 0) throw new Error('没有找到该版本的更新说明 ' + id);
  return index;
}

function syncStatus(text, published) {
  const list = entries(text);
  const target = find(list, published);
  const previous = list.findIndex((item, i) => i > target && item.status === RELEASED);
  const end = previous < 0 ? list.length : previous;
  const seen = new Set();
  for (let i = 0; i < end; i++) {
    const item = list[i];
    if (!item.version || seen.has(item.version)) throw new Error('版本标题无效或重复 ' + item.version);
    seen.add(item.version);
    if (i && compareVersions(list[i - 1].version, item.version) <= 0) throw new Error('更新记录须按版本倒序排列');
    if (i < target && item.status === RELEASED) throw new Error('清单不能回退到已发布版本之前');
    if (/^>[ \t]*(?:已发布|未发布|未单独发布|随\s*\d)/m.test(item.content)) {
      throw new Error(item.version + ' 发布状态重复、位置或格式错误');
    }
  }
  // 逆序写回，不移动正文，也不触碰上一次正式发布及更早的历史。
  for (let i = end - 1; i >= 0; i--) {
    const { start, length, status, newline } = list[i];
    const expected = i === target ? RELEASED : i > target ? bundled(published) : i ? PENDING : undefined;
    if (status === expected) continue;
    const marker = expected ? expected + newline : '';
    text = text.slice(0, start) + marker + text.slice(start + length);
  }
  return text;
}

function sections(item) {
  const parts = item.content.trim().split(/(?=^###[ \t]+)/m).map((part) => {
    const heading = part.match(/^###[ \t]+([^\r\n]+)(?:\r?\n|$)/);
    return { title: heading?.[1].trim(), body: part.slice(heading?.[0].length ?? 0).trim(), raw: part.trim() };
  });
  if (parts.some(({ title }) => /^更新弹窗/.test(title) && !/^更新弹窗(留言|摘要)$/.test(title))) {
    throw new Error(item.version + ' 请核对更新弹窗标题');
  }
  const messages = parts.filter(({ title }) => title === '更新弹窗留言' || title === '更新弹窗摘要');
  if (messages.length > 1) throw new Error(item.version + ' 只能有一段弹窗留言或摘要');
  const message = messages[0];
  if (message && !message.body) throw new Error(item.version + ' 更新弹窗留言不能为空');
  const details = parts.filter((part) => part !== message && part.title !== '开发记录');
  return { message, details };
}

function popupSummary(changelog, version) {
  const list = entries(changelog);
  const item = list[find(list, version)];
  const { message } = sections(item);
  if (!message) return '鲸鲸 ' + item.version + ' 可更新。';
  if (message.title === '更新弹窗留言') return message.body.replace(/\r\n/g, '\n');
  const lines = message.body.split(/\r?\n/).map((line) => line.trim()).filter(Boolean);
  if (lines.length > 5 || lines.some((line) => !/^- \S/.test(line) || line.replace(/^- /, '').length > 15)) {
    throw new Error('更新弹窗摘要须为 1～5 条，每条最多 15 个字符。自由文案请用「更新弹窗留言」');
  }
  return lines.join('\n');
}

function installGuidance({ buildSlim = true } = {}) {
  return buildSlim ? INSTALL_GUIDANCE : FULL_GUIDANCE;
}

function releaseNotes(changelog, version, plan) {
  const list = entries(changelog);
  const start = find(list, version);
  const current = list[start];
  const include = current.status === RELEASED ? bundled(current.version) : !current.status ? PENDING : null;
  const groups = new Map(CATEGORIES.map((name) => [name, new Set()]));
  const other = [];
  for (let i = start; i < list.length; i++) {
    const item = list[i];
    if (i !== start && (!item.version || !include || item.status !== include)) break;
    const { details } = sections(item);
    if (!details.some((part) => part.body)) throw new Error(item.version + ' 没有找到该版本的详细更新说明');
    for (const part of details) {
      const group = groups.get(part.title);
      if (!group) {
        if (part.raw) other.push(part.raw);
        continue;
      }
      // 只按顶层列表项去重，保留嵌套说明和代码块。
      for (const bullet of part.body.split(/(?=^- )/m)) {
        if (bullet.trim()) group.add(bullet.trimEnd());
      }
    }
  }
  const output = [];
  for (const [name, bullets] of groups) {
    if (bullets.size) output.push('### ' + name + '\n\n' + [...bullets].join('\n'));
  }
  return [...output, ...other, installGuidance(plan)].join('\n\n');
}

function githubBody(id, details, plan) {
  const tag = 'windows-v' + id;
  const header = releaseBanner(tag)?.markdown || '';
  const file = path.join(__dirname, 'release-copy', tag + '.md');
  if (!fs.existsSync(file)) return header + details;
  // 短文仅用于发布页，安装说明始终按本次实际生成的附件决定。
  const copy = fs.readFileSync(file, 'utf8').replace(/\r\n/g, '\n').trim();
  if (!copy || /^### (安装说明|更新弹窗|开发记录)/m.test(copy)) {
    throw new Error('请核对发布页文案 ' + tag);
  }
  return header + copy + '\n\n' + installGuidance(plan);
}

function checkRelease(changelog, current, published) {
  if (syncStatus(changelog, published) !== changelog) {
    throw new Error('发布状态与正式清单不符，请运行 node scripts/release-notes.js --sync-status');
  }
  popupSummary(changelog, current);
  releaseNotes(changelog, current);
}

function notesPlan(version, packagesFile) {
  // 标签构建使用签名后实际生成的附件。回写正式清单后，不能再用同版本相互比较。
  if (packagesFile) {
    const packages = JSON.parse(fs.readFileSync(packagesFile, 'utf8')).windows;
    if (!packages?.full) throw new Error('Windows 发布附件缺少完整安装包');
    return { buildSlim: Boolean(packages.slim) };
  }
  const published = require('../release-manifest.json');
  if (version === publishedVersion(published)) return { buildSlim: Boolean(published.packages?.slim) };
  if (version === require('../package.json').version) return readWindowsPackagePlan();
}

if (require.main === module) {
  try {
    const [, , version, ...options] = process.argv;
    const file = path.join(__dirname, '..', 'docs', 'CHANGELOG.md');
    const changelog = fs.readFileSync(file, 'utf8');
    if (version === '--sync-status') {
      const published = publishedVersion(require('../release-manifest.json'));
      const updated = syncStatus(changelog, published);
      if (updated !== changelog) fs.writeFileSync(file, updated, 'utf8');
      console.log('已核对 Windows 正式版 ' + published + ' 的发布状态');
    } else if (options.includes('--summary')) {
      process.stdout.write(popupSummary(changelog, version || '') + '\n');
    } else {
      const id = (version || '').replace(/^v/, '');
      const packages = options.indexOf('--packages');
      const plan = notesPlan(id, packages >= 0 ? options[packages + 1] : null);
      const details = releaseNotes(changelog, id, plan);
      process.stdout.write((options.includes('--github') ? githubBody(id, details, plan) : details) + '\n');
    }
  }
  catch (err) { console.error(err.message); process.exitCode = 1; }
}

module.exports = { releaseNotes, popupSummary, syncStatus, publishedVersion, checkRelease };
