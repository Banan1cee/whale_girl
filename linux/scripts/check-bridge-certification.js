'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { createHash } = require('node:crypto');
const { execFileSync } = require('node:child_process');

const EXPECTED_WECHAT_VERSION = '4.1.13.29';
const REQUIRED_ENVIRONMENTS = new Set([
  'ubuntu-24.04-x11',
  'ubuntu-24.04-wayland-xwayland',
  'ubuntu-24.04-xvfb',
  'native-server-xvfb',
  'docker-headless',
  'docker-browser',
]);
const REQUIRED_RECOVERY = new Set([
  'kernel-crash',
  'bridge-crash',
  'wechat-login-expired',
  'session-failure',
  'network-recovery',
  'submit-uncertain',
  'restart-exhausted',
  'host-restart',
]);
const REQUIRED_MIGRATIONS = new Set([
  'windows-ubuntu-desktop',
  'windows-docker',
  'ubuntu-desktop-docker',
  'docker-native-server',
  'native-server-docker',
  'docker-headless-browser-roundtrip',
]);

function readJson(file) {
  try {
    return JSON.parse(fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, ''));
  } catch (error) {
    throw new Error(`${path.basename(file)} is not valid JSON: ${error.message}`);
  }
}

function sha256File(file) {
  const digest = createHash('sha256');
  digest.update(fs.readFileSync(file));
  return digest.digest('hex');
}

function isSha256(value) {
  return typeof value === 'string' && /^[a-f0-9]{64}$/i.test(value);
}

function isCommit(value) {
  return typeof value === 'string' && /^[a-f0-9]{40}$/i.test(value);
}

function uniqueStrings(values) {
  return Array.isArray(values) ? [...new Set(values.filter(value => typeof value === 'string'))] : [];
}

function validateCertification(value, {
  parity,
  head,
  binary,
  packageFile,
  now = Date.now(),
} = {}) {
  const failures = [];
  const add = (message) => failures.push(message);
  if (!value || typeof value !== 'object' || Array.isArray(value)) {
    return { ok: false, failures: ['certification root must be an object'] };
  }
  if (value.schemaVersion !== 1) add('schemaVersion must be 1');
  if (value.certified !== true) add('certified must be true');
  if (!isCommit(value.commit)) add('commit must be a 40-character SHA');
  if (head && value.commit !== head) add(`commit ${value.commit} does not match HEAD ${head}`);
  if (value.wechatVersion !== EXPECTED_WECHAT_VERSION) {
    add(`wechatVersion must be ${EXPECTED_WECHAT_VERSION}`);
  }
  if (!value.binary || !isSha256(value.binary.sha256)) {
    add('binary.sha256 is required');
  } else if (binary && sha256File(binary) !== value.binary.sha256) {
    add('running WeChat binary SHA-256 does not match certification');
  }
  if (!value.package || !isSha256(value.package.sha256)) {
    add('package.sha256 is required');
  } else if (packageFile && sha256File(packageFile) !== value.package.sha256) {
    add('WeChat package SHA-256 does not match certification');
  }

  const evidence = value.evidence;
  if (!evidence || typeof evidence !== 'object' || Array.isArray(evidence)) {
    add('evidence object is required');
  } else {
    if (evidence.candidateCommit !== value.commit) add('evidence.candidateCommit must equal commit');
    const started = Date.parse(evidence.startedAt);
    const ended = Date.parse(evidence.endedAt);
    if (!Number.isFinite(started) || !Number.isFinite(ended) || ended <= started) {
      add('evidence start/end timestamps are invalid');
    } else {
      const durationHours = (ended - started) / 3600000;
      if (durationHours < 168) add(`long-run evidence is ${durationHours.toFixed(1)}h; 168h is required`);
      if (ended > now + 5 * 60 * 1000) add('evidence ends in the future');
    }
    const environments = new Set(uniqueStrings(evidence.environments));
    for (const environment of REQUIRED_ENVIRONMENTS) {
      if (!environments.has(environment)) add(`missing environment evidence: ${environment}`);
    }
    const recovery = new Set(uniqueStrings(evidence.recovery));
    for (const item of REQUIRED_RECOVERY) {
      if (!recovery.has(item)) add(`missing recovery evidence: ${item}`);
    }
    const migrations = new Set(uniqueStrings(evidence.migrations));
    for (const item of REQUIRED_MIGRATIONS) {
      if (!migrations.has(item)) add(`missing migration evidence: ${item}`);
    }
  }

  if (!parity || !Array.isArray(parity.features)) {
    add('feature parity is missing');
  } else {
    const incomplete = parity.features
      .filter(item => item && item.required === true && item.linux !== 'implemented')
      .map(item => item.id);
    if (incomplete.length) add(`feature parity incomplete: ${incomplete.join(', ')}`);
    const featureEvidence = evidence && evidence.featureEvidence;
    if (!featureEvidence || typeof featureEvidence !== 'object' || Array.isArray(featureEvidence)) {
      add('evidence.featureEvidence is required');
    } else {
      for (const item of parity.features.filter(feature => feature.required === true)) {
        const results = featureEvidence[item.id];
        if (!Array.isArray(results) || !results.some(result =>
          result && result.passed === true && isSha256(result.evidenceSha256))) {
          add(`feature evidence missing or incomplete: ${item.id}`);
        }
      }
    }
  }
  return {
    ok: failures.length === 0,
    failures,
    commit: value.commit,
    wechatVersion: value.wechatVersion,
    binarySha256: value.binary?.sha256 || '',
  };
}

function parseArgs(argv) {
  const args = {
    root: path.resolve(__dirname, '..', '..'),
  };
  for (let index = 0; index < argv.length; index += 1) {
    const name = argv[index];
    const next = argv[index + 1];
    if (!name.startsWith('--') || next === undefined) throw new Error(`invalid argument: ${name}`);
    args[name.slice(2).replace(/-([a-z])/g, (_, letter) => letter.toUpperCase())] = next;
    index += 1;
  }
  return args;
}

function main() {
  const args = parseArgs(process.argv.slice(2));
  const root = path.resolve(args.root);
  const certificationFile = path.resolve(args.certification || path.join(root, 'linux', 'bridge-certification.json'));
  const parityFile = path.resolve(args.parity || path.join(root, 'linux', 'feature-parity.json'));
  const binary = path.resolve(args.binary || process.env.WHALE_WECHAT_BINARY || '/usr/bin/wechat');
  const packageArg = args.package || process.env.WHALE_WECHAT_PACKAGE || '';
  const packageFile = packageArg ? path.resolve(packageArg) : '';
  const head = args.head || execFileSync('git', ['rev-parse', 'HEAD'], { cwd: root, encoding: 'utf8' }).trim();
  if (!fs.existsSync(certificationFile)) {
    throw new Error(`Linux bridge certification missing: ${path.relative(root, certificationFile)}`);
  }
  if (!fs.existsSync(binary)) throw new Error(`WeChat binary is missing: ${binary}`);
  if (!packageFile || !fs.existsSync(packageFile)) {
    throw new Error('WeChat package path is required for binary/package SHA-256 verification');
  }
  const result = validateCertification(readJson(certificationFile), {
    parity: readJson(parityFile),
    head,
    binary,
    packageFile,
  });
  if (!result.ok) throw new Error(result.failures.join('; '));
  console.log(JSON.stringify(result));
}

if (require.main === module) {
  try {
    main();
  } catch (error) {
    console.error(`Linux bridge certification failed: ${error.message}`);
    process.exit(1);
  }
}

module.exports = {
  EXPECTED_WECHAT_VERSION,
  REQUIRED_ENVIRONMENTS,
  REQUIRED_MIGRATIONS,
  REQUIRED_RECOVERY,
  isSha256,
  readJson,
  sha256File,
  validateCertification,
};
