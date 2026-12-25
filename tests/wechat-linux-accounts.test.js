'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const {
  scanWechatAccounts,
  wechatAccountsPayload,
  refreshWechatAccounts,
} = require('../src/services/wechat');

const ARTIFACTS = path.join(__dirname, '..', 'artifacts', 'wechat-linux-accounts-tests');

function fixture(name) {
  const root = path.join(ARTIFACTS, `${name}-${Date.now()}-${Math.random().toString(16).slice(2)}`);
  fs.mkdirSync(root, { recursive: true });
  return root;
}

function account(storageRoot, name) {
  const storage = path.join(storageRoot, name, 'db_storage', 'message');
  fs.mkdirSync(storage, { recursive: true });
  fs.writeFileSync(path.join(storage, 'message_0.db'), 'fixture');
}

function runtime(root) {
  return {
    config: {
      root,
      wechat: { dbDir: '', account: '' },
      paths: { dataDir: path.join(root, 'data') },
    },
    gateways: new Map(),
  };
}

test('Linux 默认发现 ~/文档/xwechat_files，不要求先手填 dbDir', () => {
  const root = fixture('default');
  const home = path.join(root, 'home');
  account(path.join(home, '文档', 'xwechat_files'), 'wxid_test_default_abcd');
  const payload = wechatAccountsPayload(runtime(root), { platform: 'linux', home });
  assert.equal(payload.dbDirSource, 'auto');
  assert.equal(payload.dbDir, path.join(home, '文档', 'xwechat_files'));
  assert.deepEqual(payload.accounts.map((item) => item.account), ['wxid_test_default_abcd']);
});

test('配置的 wechat.dbDir 必须原样生效，即使默认目录也有账号', () => {
  const root = fixture('configured');
  const home = path.join(root, 'home');
  account(path.join(home, '文档', 'xwechat_files'), 'wxid_test_default_abcd');
  const configured = path.join(root, 'manual-empty');
  fs.mkdirSync(configured, { recursive: true });
  const app = runtime(root);
  app.config.wechat.dbDir = configured;
  const payload = wechatAccountsPayload(app, { platform: 'linux', home });
  assert.equal(payload.dbDir, configured);
  assert.equal(payload.dbDirSource, 'config');
  assert.deepEqual(payload.accounts, []);
});

test('隔离环境可显式关闭 Linux home 自动发现', () => {
  const root = fixture('no-auto');
  const home = path.join(root, 'home');
  account(path.join(home, '文档', 'xwechat_files'), 'wxid_test_default_abcd');
  const payload = wechatAccountsPayload(runtime(root), {
    platform: 'linux',
    home,
    allowAutoDiscovery: false,
  });
  assert.equal(payload.dbDir, '');
  assert.equal(payload.dbDirSource, '');
  assert.deepEqual(payload.accounts, []);
});

test('四种账号布局与 daemon 保持同一口径', () => {
  const root = fixture('layouts');
  account(root, 'wxid_test_standard_aaaa');
  const nested = path.join(root, 'nested');
  account(path.join(nested, 'xwechat_files'), 'wxid_test_nested_bbbb');
  const directRoot = path.join(root, 'direct-root');
  const directAccount = path.join(directRoot, 'wxid_test_direct_ijkl');
  account(path.dirname(directAccount), path.basename(directAccount));
  const directStorage = path.join(root, 'storage', 'wxid_test_storage_cccc', 'db_storage');
  fs.mkdirSync(directStorage, { recursive: true });
  assert.deepEqual(scanWechatAccounts(root).map((item) => item.account), ['wxid_test_standard_aaaa']);
  assert.deepEqual(scanWechatAccounts(nested).map((item) => item.account), ['wxid_test_nested_bbbb']);
  assert.deepEqual(scanWechatAccounts(directAccount).map((item) => item.account), ['wxid_test_direct_ijkl']);
  assert.deepEqual(scanWechatAccounts(directStorage).map((item) => item.account), ['wxid_test_storage_cccc']);
});

test('Linux 刷新只读扫描并写 accounts.json，不启动 Windows Python 桥', async () => {
  const root = fixture('refresh');
  const home = path.join(root, 'home');
  account(path.join(home, '文档', 'xwechat_files'), 'wxid_test_refresh_abcd');
  const app = runtime(root);
  fs.mkdirSync(app.config.paths.dataDir, { recursive: true });
  fs.writeFileSync(path.join(app.config.paths.dataDir, 'accounts.json'), JSON.stringify({
    accounts: [{ account: 'wxid_test_refresh_abcd', nick: '既有昵称' }],
  }));
  const out = await refreshWechatAccounts(app, 3000, { platform: 'linux', home });
  assert.equal(out.ok, true);
  assert.equal(out.mode, 'linux-readonly');
  const cacheFile = path.join(app.config.paths.dataDir, 'accounts.json');
  const saved = JSON.parse(fs.readFileSync(cacheFile, 'utf8'));
  assert.equal(saved.dbDir, path.join(home, '文档', 'xwechat_files'));
  assert.equal(saved.accounts[0].account, 'wxid_test_refresh_abcd');
  assert.equal(saved.accounts[0].nick, '既有昵称');
  if (process.platform === 'linux') {
    assert.equal(fs.statSync(cacheFile).mode & 0o777, 0o600);
  }
});

test('Linux 缓存写入失败返回明确错误码', async () => {
  const root = fixture('refresh-error');
  const home = path.join(root, 'home');
  account(path.join(home, '文档', 'xwechat_files'), 'wxid_test_refresh_abcd');
  const app = runtime(root);
  fs.writeFileSync(app.config.paths.dataDir, 'not-a-directory');
  const out = await refreshWechatAccounts(app, 3000, { platform: 'linux', home });
  assert.equal(out.ok, false);
  assert.equal(out.code, 'accounts_cache_write_failed');
  assert.match(out.error, /^accounts_cache_write_failed：/);
});

test('Windows 分支仍走原 bridge/__main__.py 扫描入口', async () => {
  const root = fixture('windows');
  const out = await refreshWechatAccounts(runtime(root), 50, { platform: 'win32' });
  assert.equal(out.ok, false);
  assert.equal(out.error, '找不到 bridge/__main__.py');
});
