'use strict';

const fs = require('node:fs');
const path = require('node:path');

function invalid() {
  throw Object.assign(new Error('invalid_host_capability_input'), { code: 'invalid_host_capability_input' });
}

// 逐段检查，避免先递归创建目录再发现父目录是联接。双点前缀的普通文件名合法。
function pluginDataPath(root, input, kind) {
  if (!root || !path.isAbsolute(root) || typeof input !== 'string' || !input || input.includes('\0')) invalid();
  const target = path.resolve(root, input);
  const relative = path.relative(root, target);
  const parts = relative ? relative.split(path.sep) : [];
  if (path.isAbsolute(relative) || parts[0] === '..' || (!parts.length && kind !== 'directory')) invalid();
  if (process.platform === 'win32' && parts.some(part => /:|[. ]$/.test(part)
    || /^(?:con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)/i.test(part))) invalid();
  try {
    let current = root;
    if (!fs.lstatSync(root).isDirectory()) invalid();
    for (let index = 0; index < parts.length; index++) {
      current = path.join(current, parts[index]);
      const leaf = index === parts.length - 1 && kind !== 'directory';
      let stat = fs.lstatSync(current, { throwIfNoEntry: false });
      if (!stat && kind === 'log') {
        if (leaf) return current;
        fs.mkdirSync(current);
        stat = fs.lstatSync(current);
      }
      if (!stat || stat.isSymbolicLink() || (leaf ? !stat.isFile() : !stat.isDirectory())) invalid();
      if (leaf && kind === 'log' && stat.nlink !== 1) invalid();
    }
    return target;
  } catch { invalid(); }
}

module.exports = { pluginDataPath };
