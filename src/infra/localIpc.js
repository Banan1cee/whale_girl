'use strict';

const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { spawnSync } = require('node:child_process');

// 每个请求分别授权，不能把 keep-alive 上一次请求的身份沿用到下一次。
const verified = new WeakSet();

function isLocalRequest(req) {
  const ip = req.socket?.remoteAddress;
  return verified.has(req) || ip === '127.0.0.1' || ip === '::1' || ip === '::ffff:127.0.0.1';
}

function takeSession(env, platform = process.platform) {
  const name = env.WHALE_DESKTOP_PIPE;
  const key = env.WHALE_DESKTOP_KEY;
  delete env.WHALE_DESKTOP_PIPE;
  delete env.WHALE_DESKTOP_KEY;
  if (!name || !key || !/^[a-f0-9]{64}$/.test(key)) throw new Error('本地会话参数无效');
  if (platform === 'win32') {
    if (!/^\\\\\.\\pipe\\whale-[a-f0-9]{32}$/.test(name)) throw new Error('桌面管道名称无效');
  } else {
    // Unix 地址长度包括结尾 NUL，超长时部分运行库会静默截断。
    if (!name.startsWith('/') || path.normalize(name) !== name || Buffer.byteLength(name) > 103
        || path.basename(name) !== 'kernel.sock') throw new Error('本地套接字路径无效');
    const dir = path.dirname(name);
    const stat = fs.lstatSync(dir);
    if (!stat.isDirectory() || stat.uid !== process.getuid() || (stat.mode & 0o077)
        || fs.realpathSync(dir) !== dir || fs.lstatSync(name, { throwIfNoEntry: false })) throw new Error('本地套接字目录不安全或地址已占用');
  }
  return { path: name, key };
}

function restrictSession(session, root) {
  if (process.platform !== 'win32') {
    fs.chmodSync(session.path, 0o600);
    return;
  }
  // libuv 不提供设置私有 DACL 的接口。内置 Python 只在启动时打开一次管道，
  // 核对服务端 PID 后收紧权限。运行期间不需要转发进程。
  const bundled = path.join(root, 'runtime', 'python', 'python.exe');
  const helper = path.join(root, 'bridge', 'desktop_pipe_acl.py');
  const result = spawnSync(fs.existsSync(bundled) ? bundled : 'python',
    ['-IB', helper, String(process.pid)], {
      input: session.path + '\n', windowsHide: true, timeout: 8000, encoding: 'utf8',
    });
  if (result.status !== 0) {
    const code = result.error?.code || result.stderr?.match(/WinError \d+/)?.[0] || result.status;
    throw new Error('无法设置本地管道访问权限，请检查 Python 运行库和当前用户权限（' + code + '）');
  }
}

function authorize(req, session) {
  const key = req.headers['x-whale-desktop-key'];
  delete req.headers['x-whale-desktop-key'];
  if (typeof key !== 'string' || !/^[a-f0-9]{64}$/.test(key)
      || !crypto.timingSafeEqual(Buffer.from(key), Buffer.from(session.key))) return false;
  verified.add(req);
  return true;
}

module.exports = { takeSession, restrictSession, authorize, isLocalRequest };
