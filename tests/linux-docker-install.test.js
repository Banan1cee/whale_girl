'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { spawnSync } = require('node:child_process');

const root = path.resolve(__dirname, '..');
const read = name => fs.readFileSync(path.join(root, name), 'utf8');
const docker = 'installer/linux/docker';
const sha256 = 'd5b21c6e21186a58b2c2fd41712a4ef90f9452735931a6b8500e85c5b0913b0b';

test('Docker release gate accepts only the shared FFmpeg helper in bridge', {
  skip: process.platform === 'win32' && 'Docker release checks run in Linux sh',
}, t => {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'docker-payload-'));
  t.after(() => fs.rmSync(temp, { recursive: true, force: true }));
  const dir = path.join(temp, 'payload');
  require('../scripts/package-payload').stage('docker', dir);
  const checks = read(`${docker}/build-release.sh`).split('\n')
    .filter(line => /^\s+test .*\bbridge\b/.test(line));
  assert.ok(checks.length);
  const check = () => spawnSync('sh', ['-ec', checks.join('\n')], { cwd: dir }).status;
  assert.equal(check(), 0, 'staged Docker payload');
  const helper = path.join(dir, 'bridge/ffmpeg_runtime.py');
  const extra = path.join(dir, 'bridge/.unexpected');
  fs.writeFileSync(extra, '');
  assert.equal(check(), 1, 'extra bridge file');
  fs.unlinkSync(extra);
  fs.unlinkSync(helper);
  assert.equal(check(), 1, 'missing FFmpeg helper');
  fs.symlinkSync('../server.js', helper);
  assert.equal(check(), 1, 'unexpected bridge symlink');
});

test('browser Compose and standalone builds use the same verified Selkies 2.3.2 Ubuntu index', () => {
  const pinned = 'ghcr.io/selkies-project/selkies/base@sha256:f414680b45234d6ad4bf92f707158641470077676c35189f4aaa4d9c0fbeec97';
  for (const file of ['Dockerfile.browser', 'docker-compose.browser.yml']) {
    assert.ok(read(`${docker}/${file}`).includes('${SELKIES_BASE_IMAGE:-' + pinned + '}'), file);
  }
});

for (const edition of ['browser', 'headless']) {
  test(`${edition} builds without manual WeChat settings and overrides saved desktop mode`, () => {
    const config = read(`${docker}/docker-compose.${edition}.yml`);
    assert.ok(config.includes('${WECHAT_DEB_URL:-https://dldir1v6.qq.com/weixin/Universal/Linux/WeChatLinux_x86_64.deb}'));
    assert.ok(config.includes('${WECHAT_DEB_SHA256:-' + sha256 + '}'));
    assert.ok(config.includes(`WHALE_LINUX_BROWSER_DESKTOP: "${edition === 'browser' ? 1 : 0}"`));
    assert.match(read(`${docker}/Dockerfile.${edition}`), /python3 -B -c .*check_client_version\(\)/);
  });
  test(`${edition} rejects invalid local build inputs without downloading replacements`, {
    skip: process.platform !== 'linux' && 'Linux build shell',
  }, t => {
    const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'docker-inputs-'));
    t.after(() => fs.rmSync(temp, { recursive: true, force: true }));
    const recipe = read(`${docker}/Dockerfile.${edition}`).replace(/\\\r?\n/g, ' ');
    assert.match(recipe, /^FROM scratch AS whale_inputs$/m);
    const steps = [...recipe.matchAll(/^RUN --mount=type=bind,from=whale_inputs,target=\/run\/whale-inputs,readonly (.+)$/gm)];
    assert.equal(steps.length, 2);
    const run = script => spawnSync('sh', ['-ec', script
      .replaceAll('/run/whale-inputs', '"$INPUT_DIR"')
      .replaceAll('/tmp/wechat.deb', '"$INPUT_DIR"/copy.deb')
      .replaceAll(' /out', ' "$INPUT_DIR"/out')], {
      env: { ...process.env, INPUT_DIR: temp, WECHAT_DEB_SHA256: sha256 }, cwd: root, encoding: 'utf8',
    });
    const wechat = steps[1][1].split('&& (dpkg')[0];
    assert.doesNotMatch(wechat, /dpkg|apt-get/);
    for (const [name, step, error] of [
      ['ffmpeg-9.1.tar.xz', steps[0][1], /does not match source.lock.json/],
      ['wechat.deb', wechat, /WeChat package checksum mismatch/],
    ]) {
      const file = path.join(temp, name);
      fs.writeFileSync(file, 'invalid');
      const result = run(step);
      assert.equal(result.status, 1, result.stderr);
      assert.match(result.stderr, error);
      fs.unlinkSync(file);
      fs.symlinkSync('missing', file);
      assert.equal(run(step).status, 1);
    }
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
  function config(overrides = {}, files = []) {
    const env = { ...process.env, COMPOSE_DISABLE_ENV_FILE: '1' };
    for (const name of Object.keys(env)) {
      if (/^(WHALE_|WECHAT_DEB_|SELKIES_|COMPOSE_(PROJECT_NAME|FILE|ENV_FILES))/.test(name)) delete env[name];
    }
    const result = spawnSync('docker', ['compose', '-f', 'compose.yaml', ...files, 'config', '--format', 'json'], {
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
    assert.equal(service.build.additional_contexts, undefined);
    const withInputs = config({ WHALE_EDITION: edition, WHALE_BUILD_INPUTS: root },
      ['-f', `${docker}/compose.build-inputs.yml`]).services['whale-girl'];
    assert.equal(withInputs.build.additional_contexts.whale_inputs, root);
    assert.equal(withInputs.build.args.WECHAT_DEB_SHA256, sha256);
    assert.equal(withInputs.build.dockerfile, service.build.dockerfile);
    assert.deepEqual(withInputs.volumes, service.volumes);
    assert.equal(service.environment.WHALE_LINUX_PROFILE, `server-${edition}`);
    assert.deepEqual(service.ports.map(p => [p.host_ip, String(p.published), p.target]), [['127.0.0.1', port, 8788]]);
    assert.deepEqual(service.volumes.map(v => v.target).sort(), ['/config', '/data']);
  }
  assert.equal(light.services['whale-girl'].build.args.WECHAT_DEB_URL, 'https://mirror.invalid/verified.deb');
});
