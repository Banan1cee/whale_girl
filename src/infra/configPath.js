'use strict';
const fs = require('node:fs');
const path = require('node:path');
const { resolveRuntimePaths } = require('./platform');
const { replaceFileAtomicSync } = require('./atomicFile');

// 新目录优先；没有新配置时继续兼容根目录，读取过程不搬动用户文件。
function configPath(root, env = process.env) {
  const current = resolveRuntimePaths(root, env).configFile;
  const legacy = path.join(root, 'config.json');
  return fs.existsSync(current) || !fs.existsSync(legacy) ? current : legacy;
}

// Linux 直接运行内核时不一定经过启动脚本的 umask。配置和服务商密钥
// 每次原子替换都要显式保护，新目录也只能由当前用户访问。
function writeConfigFile(file, contents, createOnly = false) {
  const privateMode = process.platform === 'linux';
  fs.mkdirSync(path.dirname(file), { recursive: true, mode: privateMode ? 0o700 : 0o777 });
  replaceFileAtomicSync(file, contents, 'utf8', {
    mode: privateMode ? 0o600 : undefined,
    createOnly,
  });
}

module.exports = { configPath, writeConfigFile };
