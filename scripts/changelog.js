'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { compareVersions, parseVersion } = require('./version-policy');

const VERSION_DIR = /^\d+\.\d+$/;
const VERSION_HEADING = /^##\s+v?(\d+\.\d+(?:\.\d+){0,2})\s*$/gm;

function mainChangelogFiles(root, fileSystem = fs) {
  const docs = path.join(root, 'docs');
  const files = [];
  let names = [];
  try {
    names = fileSystem.readdirSync(docs);
  } catch {
    names = [];
  }

  const versionDirs = names
    .filter((name) => VERSION_DIR.test(name))
    .sort((left, right) => compareVersions(`${right}.0`, `${left}.0`));
  for (const name of versionDirs) {
    const file = path.join(docs, name, 'CHANGELOG.md');
    if (fileSystem.existsSync(file)) files.push(file);
  }

  const rootFile = path.join(docs, 'CHANGELOG.md');
  if (fileSystem.existsSync(rootFile)) files.push(rootFile);
  return files;
}

function collectEntries(root, fileSystem = fs) {
  const entries = [];
  for (const file of mainChangelogFiles(root, fileSystem)) {
    const text = fileSystem.readFileSync(file, 'utf8');
    const headings = [...text.matchAll(VERSION_HEADING)];
    for (let index = 0; index < headings.length; index += 1) {
      const match = headings[index];
      const raw = match[1];
      const parts = raw.split('.').map(Number);
      const end = index + 1 < headings.length ? headings[index + 1].index : text.length;
      entries.push({
        raw,
        maj: parts[0],
        min: parts[1],
        pat: parts[2] === undefined ? 0 : parts[2],
        hot: parts[3] === undefined ? 0 : parts[3],
        body: text.slice(match.index + match[0].length, end).trim(),
        file,
      });
    }
  }
  entries.sort((left, right) => compareVersions(right.raw, left.raw));
  return entries;
}

function activeChangelogPath(root, version) {
  const parts = parseVersion(version).parts;
  if (parts[0] >= 4) {
    return path.join(root, 'docs', `${parts[0]}.${parts[1]}`, 'CHANGELOG.md');
  }
  return path.join(root, 'docs', 'CHANGELOG.md');
}

function allChangelogText(root, fileSystem = fs) {
  return mainChangelogFiles(root, fileSystem)
    .map((file) => fileSystem.readFileSync(file, 'utf8').trim())
    .filter(Boolean)
    .join('\n\n');
}

module.exports = {
  activeChangelogPath,
  allChangelogText,
  collectEntries,
  mainChangelogFiles,
};
