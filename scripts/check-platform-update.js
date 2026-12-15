'use strict';

const { compareVersions, parseVersion } = require('./version-policy');
const { packageNames, imageReferences } = require('./platform-releases');
const { resolvePlatform } = require('./platform-version');

function selectUpdate(platform, current, feed, nodeVersion = process.versions.node, edition = process.env.WHALE_LINUX_PROFILE) {
  if (!['docker', 'linux'].includes(platform) || feed?.platform !== platform) throw new Error('更新平台不匹配');
  const version = feed.latest;
  if (version === null) return { platform, current, latest: null, available: false };
  const { full: name, slim } = packageNames(platform, version);
  if (typeof version !== 'string' || parseVersion(version).version !== version ||
      feed.tag !== platform + '-v' + version || !Array.isArray(feed.files) || !feed.files.includes(name)) {
    throw new Error('更新清单无效');
  }
  const images = platform === 'docker' && imageReferences(version, feed.images);
  const flavor = String(edition || '').replace(/^server-/, '');
  const compatible = platform === 'linux' ? Number(nodeVersion.split('.')[0]) >= 22 :
    images && Object.hasOwn(images, flavor);
  const selected = compatible && feed.files.includes(slim) ? slim : name;
  const meta = feed.packages?.[selected === slim ? 'slim' : 'full'];
  return { platform, current, latest: version, available: compareVersions(version, current) > 0,
    ...(images && Object.hasOwn(images, flavor) ? { image: images[flavor] } : {}),
    ...(meta?.name === selected && /^[a-f0-9]{64}$/.test(meta.sha256) ? { bytes: meta.bytes, sha256: meta.sha256 } : {}),
    download: 'https://github.com/whalegirl12/whale_girl/releases/download/' + feed.tag + '/' + selected };
}

async function check() {
  const pkg = require('../package.json');
  const platform = pkg.platform || (process.env.WHALE_PLATFORM === 'docker' ||
    require('node:fs').existsSync('/.dockerenv') ? 'docker' : 'linux');
  const current = pkg.platform ? pkg.version : resolvePlatform(platform).version;
  const response = await fetch('https://wgirl.zyyc.cc/updates/' + platform + '.json', { signal: AbortSignal.timeout(8000) });
  if (!response.ok) throw new Error('HTTP ' + response.status);
  console.log(JSON.stringify(selectUpdate(platform, current, await response.json()), null, 2));
}

module.exports = { selectUpdate };
if (require.main === module) check().catch(error => {
  console.error(require('../src/infra/errors').describeError(error));
  process.exitCode = 1;
});
