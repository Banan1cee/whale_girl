'use strict';

const { compareVersions, parseVersion } = require('./version-policy');
const { resolvePlatform } = require('./platform-version');

function selectUpdate(platform, current, feed, nodeVersion = process.versions.node) {
  if (!['docker', 'linux'].includes(platform) || feed?.platform !== platform) throw new Error('更新平台不匹配');
  const version = feed.latest;
  if (version === null) return { platform, current, latest: null, available: false };
  const name = (platform === 'docker' ? 'whale-docker-' : 'whale-linux-server-') + version + '.tar.gz';
  if (typeof version !== 'string' || parseVersion(version).version !== version ||
      feed.tag !== platform + '-v' + version || !Array.isArray(feed.files) || !feed.files.includes(name)) {
    throw new Error('更新清单无效');
  }
  const slim = name.replace('.tar.gz', '-slim.tar.gz');
  const selected = platform === 'linux' && Number(nodeVersion.split('.')[0]) >= 22 && feed.files.includes(slim) ? slim : name;
  return { platform, current, latest: version, available: compareVersions(version, current) > 0,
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
