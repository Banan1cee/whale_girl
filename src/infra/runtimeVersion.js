'use strict';

const pkg = require('../../package.json');
// Linux 发布版的 version 属于独立更新通道，插件协议跟随内核版本。
const coreVersion = pkg.platform === 'linux' && pkg.coreVersion || pkg.version;
module.exports = { coreVersion, packageVersion: pkg.version };
