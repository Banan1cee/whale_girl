'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { createHash } = require('node:crypto');
const { execFileSync } = require('node:child_process');
const { publishedVersion } = require('./windows-packages');

const inventory = 'files.sha256.json';
const digest = bytes => createHash('sha256').update(bytes).digest('hex');

function slimInclude(previous, current) {
  const before = JSON.parse(previous);
  const after = JSON.parse(current);
  const remove = [];
  const copy = [];
  for (const file of new Set([...Object.keys(before), ...Object.keys(after), inventory])) {
    if (file === inventory ? digest(previous) === digest(current) : before[file] === after[file]) continue;
    // 路径会进入 Inno 源码，只接受 runtime 下明确的相对文件名。
    if (file.split('/').some(part => !part || /[\\:*?"<>|{}\x00-\x1f]|[. ]$/.test(part))) {
      throw new Error('非法运行库路径：' + file);
    }
    const name = file.replaceAll('/', '\\');
    if (file !== inventory && !Object.hasOwn(after, file)) {
      remove.push('Type: files; Name: "{app}\\runtime\\' + name + '"');
    } else {
      const dir = name.includes('\\') ? name.slice(0, name.lastIndexOf('\\')) : '';
      copy.push('Source: "..\\runtime\\' + name + '"; DestDir: "{app}\\runtime' + dir + '"; Flags: ignoreversion');
    }
  }
  return ['#define PreviousInventory "' + digest(previous) + '"',
    '[InstallDelete]', ...remove, '[Files]', ...copy, ''].join('\n');
}

if (require.main === module) {
  const tag = 'windows-v' + publishedVersion(require('../release-manifest.json'));
  const previous = execFileSync('gh', ['api', '-H', 'Accept: application/vnd.github.raw+json',
    'repos/{owner}/{repo}/contents/runtime/' + inventory + '?ref=' + tag], { maxBuffer: 16 * 1024 * 1024 });
  fs.mkdirSync('artifacts', { recursive: true });
  const current = fs.readFileSync(path.join('runtime', inventory));
  fs.writeFileSync('artifacts/slim.iss', '\uFEFF' + slimInclude(previous, current));
}

module.exports = { slimInclude };
