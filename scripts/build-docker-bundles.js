'use strict';

const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const { execFileSync } = require('node:child_process');
const { resolvePlatform } = require('./platform-version');
const { imageReferences, packageNames } = require('./platform-releases');
const { report } = require('./package-report');

function build(out, refs, previous = []) {
  const { version } = resolvePlatform('docker');
  const images = imageReferences(version, refs);
  if (!images && (refs || process.env.GITHUB_REF_TYPE === 'tag')) throw new Error('缺少正式镜像摘要');
  const metadata = { version, images, candidate: !images };
  const names = packageNames('docker', version);
  const root = path.resolve(__dirname, '..');
  const dir = path.join(root, 'installer/linux/docker');
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-compose-'));
  const name = 'whale-docker-' + version;
  const stage = path.join(tmp, name);
  const write = (file, data) => fs.writeFileSync(path.join(stage, file), data, { mode: file.endsWith('.sh') ? 0o755 : 0o644 });
  const pack = file => execFileSync('tar', ['-C', tmp, '-I', 'gzip -9 -n', '-cf', path.resolve(out, file), name]);
  try {
    fs.mkdirSync(stage);
    fs.mkdirSync(out, { recursive: true });
    const descriptor = JSON.stringify(metadata, null, 2) + '\n';
    fs.writeFileSync(path.join(out, 'docker-images.json'), descriptor);
    write('docker-images.json', descriptor);
    for (const ext of ['cmd', 'ps1', 'sh']) {
      const file = 'docker-update.' + ext;
      const script = fs.readFileSync(path.join(dir, file), 'utf8')
        .replace('@BROWSER@', images?.browser || 'unpublished')
        .replace('@HEADLESS@', images?.headless || 'unpublished');
      write(file, script);
    }
    pack(names.slim);
    for (const file of ['docker-start.sh', 'docker-start.cmd']) write(file, fs.readFileSync(path.join(root, file)));
    write('compose.yaml', fs.readFileSync(path.join(root, 'compose.yaml'), 'utf8')
      .replace('installer/linux/docker/', '').replace(/    build:\r?\n      context: \.\r?\n/, ''));
    for (const edition of ['browser', 'headless']) {
      const file = 'docker-compose.' + edition + '.yml';
      const source = fs.readFileSync(path.join(dir, file), 'utf8');
      write(file, source.replace(/    build:[\s\S]*?    image: [^\n]*/, '    image: ' +
        (images?.[edition] || 'ghcr.io/whalegirl12/whale_girl:' + edition + '-' + version)));
    }
    write('.env.example', fs.readFileSync(path.join(dir, 'release.env.example'), 'utf8')
      .replace(/^# (仅在|WECHAT_DEB_URL|WHALE_IMAGE).*[\r\n]+/gm, '').replace('源码根目录', '部署目录'));
    write('README.md', [
      '# 鲸鲸 Docker', '',
      '请先核对 SHA256SUMS.txt 并备份数据。需要 Docker Compose 和网络连接。',
      '首次部署运行 docker-start.cmd 或 sh docker-start.sh。可复制 .env.example 为 .env 选择版本和端口。',
      '升级包解压到单独目录，在原部署目录调用新版 docker-update.cmd 或 sh /path/to/docker-update.sh。',
      '原源码部署迁移后请用 docker compose up -d --no-build --wait 启动，避免旧脚本重新构建。',
      '升级失败时检查 docker compose logs。仅回退镜像，数据迁移需要使用备份恢复。', ''
    ].join('\n'));
    pack(names.full);
    report('docker', out, previous);
  } finally { fs.rmSync(tmp, { recursive: true, force: true }); }
}
module.exports = { build };
if (require.main === module) {
  const [out, refs, history] = process.argv.slice(2);
  build(out, refs === '-' ? null : JSON.parse(fs.readFileSync(refs, 'utf8')),
    history ? JSON.parse(fs.readFileSync(history, 'utf8')).flat() : []);
}
