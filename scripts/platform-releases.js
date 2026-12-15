'use strict';

const { PLATFORMS } = require('./platform-version');
const { compareVersions, parseVersion } = require('./version-policy');

// 只从已发布的正式版中挑选有对应文件的标签，避免预览版、空标签和其他系统抢占更新。
function platformFeeds(releases, { desktop = false } = {}) {
  const feeds = Object.fromEntries(Object.keys(PLATFORMS).map(platform => [platform, { platform, latest: null }]));
  for (const item of releases) {
    if (item.draft || item.prerelease || !item.published_at || !Array.isArray(item.assets)) continue;
    const platform = Object.keys(PLATFORMS).find(key => item.tag_name?.startsWith(PLATFORMS[key].prefix));
    if (!platform) continue;
    const version = item.tag_name.slice(PLATFORMS[platform].prefix.length);
    try { if (parseVersion(version).version !== version) continue; } catch { continue; }
    const names = new Set(item.assets.filter(a => a.state == null || a.state === 'uploaded').map(a => a.name));
    const files = {
      windows: ['whale-girl-' + version + '-setup.exe', 'SHA256SUMS.txt', 'release-manifest.json'],
      linux: ['whale-linux-server-' + version + '.tar.gz'],
      docker: ['whale-docker-' + version + '.tar.gz'],
      macos: ['whale-macos-' + version + '.dmg'],
      android: ['whale-android-' + version + '.apk'],
    }[platform];
    if (platform === 'linux' && desktop) {
      const desktopName = 'whale-linux-desktop-' + version + '.tar.gz';
      files[0] = desktopName;
    }
    if (!files.every(name => names.has(name))) continue;
    if (feeds[platform].latest && compareVersions(version, feeds[platform].latest) <= 0) continue;
    const slim = platform === 'windows' ? 'whale-girl-' + version + '-slim.exe' :
      platform === 'linux' ? files[0].replace('.tar.gz', '-slim.tar.gz') : null;
    if (slim && names.has(slim)) files.push(slim);
    feeds[platform] = { platform, latest: version, tag: item.tag_name, files,
      release_notes: String(item.name || item.tag_name), release_details: String(item.body || '').slice(0, 32000) };
  }
  return feeds;
}

module.exports = { platformFeeds };
