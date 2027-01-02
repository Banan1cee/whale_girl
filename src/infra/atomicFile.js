'use strict';

const fs = require('node:fs');
const crypto = require('node:crypto');

/** 只负责完整字节替换；序列化、目录、备份及失败策略仍由调用方决定。 */
function replaceFileAtomicSync(target, contents, encoding = 'utf8', { mode, createOnly = false } = {}) {
  const temporary = target + '.' + crypto.randomUUID() + '.tmp';
  let descriptor;
  let owned = false;
  try {
    descriptor = mode === undefined ? fs.openSync(temporary, 'wx') : fs.openSync(temporary, 'wx', mode);
    owned = true;
    fs.writeFileSync(descriptor, contents, encoding);
    fs.closeSync(descriptor);
    descriptor = undefined;
    if (createOnly) {
      // 只发布已写完的文件。另一个进程抢先创建了目标时，绝不以模板覆盖它。
      try {
        fs.linkSync(temporary, target);
      } catch (error) {
        // 部分挂载卷不支持硬链接，仍然要求目标不存在，并继承临时文件的私有权限。
        if (!['EPERM', 'ENOSYS', 'EOPNOTSUPP'].includes(error.code)) throw error;
        fs.copyFileSync(temporary, target, fs.constants.COPYFILE_EXCL);
      }
      return;
    }
    fs.renameSync(temporary, target);
    owned = false;
  } finally {
    if (descriptor !== undefined) {
      try { fs.closeSync(descriptor); } catch { /* 不用关闭错误覆盖原始失败 */ }
    }
    if (owned) {
      // 只清理由本次 exclusive open 创建的文件；清理失败不覆盖原始错误。
      try { fs.unlinkSync(temporary); } catch { /* 保留主错误 */ }
    }
  }
}

module.exports = { replaceFileAtomicSync };
