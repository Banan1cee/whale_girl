'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { spawnSync } = require('node:child_process');

const root = path.resolve(__dirname, '..');
const read = name => fs.readFileSync(path.join(root, name), 'utf8');
const docker = 'installer/linux/docker';
const sha256 = 'd5b21c6e21186a58b2c2fd41712a4ef90f9452735931a6b8500e85c5b0913b0b';

for (const edition of ['browser', 'headless']) {
  test(`${edition} builds without manual WeChat settings and overrides saved desktop mode`, () => {
    const config = read(`${docker}/docker-compose.${edition}.yml`);
    assert.ok(config.includes('${WECHAT_DEB_URL:-https://dldir1v6.qq.com/weixin/Universal/Linux/WeChatLinux_x86_64.deb}'));
    assert.ok(config.includes('${WECHAT_DEB_SHA256:-' + sha256 + '}'));
    assert.ok(config.includes(`WHALE_LINUX_BROWSER_DESKTOP: "${edition === 'browser' ? 1 : 0}"`));
    assert.match(read(`${docker}/Dockerfile.${edition}`), /python3 -B -c .*check_client_version\(\)/);
  });
}

test('Docker context omits host runtimes, environment files and user data', () => {
  const patterns = read('.dockerignore').split(/\r?\n/);
  for (const pattern of ['runtime', '**/.env', '**/.env.*', '**/config.json', 'data', 'artifacts']) {
    assert.ok(patterns.includes(pattern), pattern);
  }
});

const hasCompose = spawnSync('docker', ['compose', 'version'], { stdio: 'ignore' }).status === 0;
test('root Compose selects the edition and preserves volumes, pins and loopback binding', {
  skip: !hasCompose && !process.env.REQUIRE_DOCKER_COMPOSE && 'Docker Compose unavailable',
}, () => {
  function config(overrides = {}) {
    const env = { ...process.env, COMPOSE_DISABLE_ENV_FILE: '1' };
    for (const name of Object.keys(env)) {
      if (/^(WHALE_|WECHAT_DEB_|SELKIES_|COMPOSE_(PROJECT_NAME|FILE|ENV_FILES))/.test(name)) delete env[name];
    }
    const result = spawnSync('docker', ['compose', '-f', 'compose.yaml', 'config', '--format', 'json'], {
      cwd: root, encoding: 'utf8', env: { ...env, ...overrides },
    });
    assert.equal(result.status, 0, result.stderr);
    return JSON.parse(result.stdout);
  }
  const browser = config();
  const light = config({ WHALE_EDITION: 'headless', WHALE_CONSOLE_PORT: '18789',
    WECHAT_DEB_URL: 'https://mirror.invalid/verified.deb' });
  assert.equal(browser.name, 'whale-girl');
  assert.deepEqual(browser.volumes, light.volumes);
  for (const [model, edition, port] of [[browser, 'browser', '8788'], [light, 'headless', '18789']]) {
    const service = model.services['whale-girl'];
    assert.equal(path.resolve(service.build.context), root);
    assert.equal(service.build.dockerfile, `${docker}/Dockerfile.${edition}`);
    assert.equal(service.stop_grace_period, '45s');
    assert.equal(service.image, `whale-girl:${edition}-local`);
    assert.equal(service.build.args.WECHAT_DEB_SHA256, sha256);
    assert.equal(service.environment.WHALE_LINUX_PROFILE, `server-${edition}`);
    assert.deepEqual(service.ports.map(p => [p.host_ip, String(p.published), p.target]), [['127.0.0.1', port, 8788]]);
    assert.deepEqual(service.volumes.map(v => v.target).sort(), ['/config', '/data']);
  }
  assert.equal(light.services['whale-girl'].build.args.WECHAT_DEB_URL, 'https://mirror.invalid/verified.deb');
});
