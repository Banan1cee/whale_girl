'use strict';

// 打包、启动、自检和更新选择共用同一个最低版本，避免只看主版本误收 24.23。
const required = require('../../package.json').engines.node;
const minimum = required.replace(/^>=/, '').split('.').map(Number);

function supported(version = process.versions.node) {
  const match = /^v?(\d+)\.(\d+)\.(\d+)$/.exec(String(version));
  if (!match) return false;
  for (let i = 0; i < 3; i++) {
    const part = Number(match[i + 1]);
    if (part !== minimum[i]) return part > minimum[i];
  }
  return true;
}

module.exports = { required, supported };
if (require.main === module) {
  console.log(process.version);
  if (!supported()) process.exitCode = 1;
}
