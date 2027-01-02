'use strict';

const { PLATFORMS } = require('./platform-version');
const { compareVersions, parseVersion } = require('./version-policy');

// 发布页装饰只属于对应标签，官网镜像也只接受这里指定的本地图片。
function releaseBanner(tag) {
  if (tag !== 'windows-v4.10.0') return null;
  const site = 'https://wgirl.zyyc.cc/';
  const image = 'images/release-4.10.webp';
  const alt = '鲸鲸新版本 4.10';
  const url = 'https://raw.githubusercontent.com/Banan1cee/whale_girl/' + tag + '/website/' + image;
  return { image, alt, markdown: '[![' + alt + '](' + url + ')](' + site + ')\n\n[鲸鲸官网](' + site + ')\n\n' };
}

function releaseContent(item) {
  const banner = releaseBanner(item.tag_name);
  const body = String(item.body || '');
  if (banner) {
    const text = body.replace(/\r\n/g, '\n');
    if (text.startsWith(banner.markdown)) return { banner, body: text.slice(banner.markdown.length) };
  }
  return { banner: null, body };
}

function packageNames(platform, version, desktop = false) {
  const full = {
    windows: 'whale-girl-' + version + '-setup.exe',
    linux: 'whale-linux-' + (desktop ? 'desktop-' : 'server-') + version + '.tar.gz',
    docker: 'whale-docker-' + version + '.tar.gz',
    macos: 'whale-macos-' + version + '.dmg',
    android: 'whale-android-' + version + '.apk',
  }[platform];
  return { full, slim: full.replace(/-setup\.exe$/, '-slim.exe').replace(/(\.tar\.gz|\.dmg|\.apk)$/, '-slim$1') };
}

function imageReferences(version, images) {
  const result = {};
  for (const edition of ['browser', 'headless']) {
    const prefix = 'ghcr.io/banan1cee/whale_girl:' + edition + '-' + version + '@sha256:';
    const value = images?.[edition];
    if (typeof value !== 'string' || !value.startsWith(prefix) || !/^[a-f0-9]{64}$/.test(value.slice(prefix.length))) return null;
    result[edition] = value;
  }
  return result;
}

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
    const { full, slim } = packageNames(platform, version, desktop);
    const files = platform === 'windows' ? [full, 'SHA256SUMS.txt', 'release-manifest.json'] : [full];
    if (!files.every(name => names.has(name))) continue;
    if (feeds[platform].latest && compareVersions(version, feeds[platform].latest) <= 0) continue;
    if (names.has(slim)) files.push(slim);
    const packages = {};
    for (const [kind, name] of Object.entries({ full, slim })) {
      if (!names.has(name)) continue;
      const asset = item.assets.find(a => a.name === name);
      if (Number.isSafeInteger(asset.size) && asset.size > 0 && /^sha256:[a-f0-9]{64}$/.test(asset.digest)) {
        packages[kind] = { name, bytes: asset.size, sha256: asset.digest.slice(7) };
      }
    }
    const images = platform === 'docker' && imageReferences(version, item.images);
    const runtime = platform === 'windows' && /^[a-f0-9]{64}$/.test(item.runtime_id);
    const details = platform === 'windows' && typeof item.manifestDetails === 'string'
      ? item.manifestDetails : releaseContent(item).body;
    feeds[platform] = { platform, latest: version, tag: item.tag_name, files, packages,
      ...(images ? { images } : {}), ...(runtime ? { runtime_id: item.runtime_id } : {}),
      release_notes: String(item.name || item.tag_name), release_details: details.slice(0, 32000) };
  }
  return feeds;
}

module.exports = { platformFeeds, packageNames, imageReferences, releaseBanner, releaseContent };
