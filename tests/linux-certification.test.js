'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { createHash } = require('node:crypto');
const {
  REQUIRED_ENVIRONMENTS,
  REQUIRED_MIGRATIONS,
  REQUIRED_RECOVERY,
  validateCertification,
} = require('../linux/scripts/check-bridge-certification');

const sha = value => createHash('sha256').update(value).digest('hex');
const head = '1'.repeat(40);

function fixture() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'whale-certification-'));
  const binary = path.join(root, 'wechat');
  fs.writeFileSync(binary, 'fake-wechat-binary');
  const features = [
    { id: 'status', required: true, linux: 'implemented' },
    { id: 'text-send', required: true, linux: 'implemented' },
  ];
  const evidence = {
    candidateCommit: head,
    startedAt: '2026-01-01T00:00:00.000Z',
    endedAt: '2026-01-08T00:00:01.000Z',
    environments: [...REQUIRED_ENVIRONMENTS],
    recovery: [...REQUIRED_RECOVERY],
    migrations: [...REQUIRED_MIGRATIONS],
    featureEvidence: Object.fromEntries(features.map(feature => [feature.id, [{
      platform: 'ubuntu-24.04-x11',
      passed: true,
      evidenceSha256: sha(feature.id),
    }]])),
  };
  const certification = {
    schemaVersion: 1,
    certified: true,
    commit: head,
    wechatVersion: '4.1.13.29',
    binary: { path: binary, sha256: sha('fake-wechat-binary') },
    package: { sha256: sha('fake-package') },
    evidence,
  };
  return {
    binary,
    certification,
    parity: { features },
    options: { head, binary, now: Date.parse('2026-01-09T00:00:00.000Z') },
  };
}

test('complete seven-day evidence passes certification', () => {
  const value = fixture();
  const result = validateCertification(value.certification, {
    parity: value.parity,
    ...value.options,
  });
  assert.equal(result.ok, true, result.failures.join('; '));
});

test('binary hash and feature parity mismatches fail closed', () => {
  const value = fixture();
  value.certification.binary.sha256 = sha('other');
  value.parity.features[1].linux = 'certification-required';
  const result = validateCertification(value.certification, {
    parity: value.parity,
    ...value.options,
  });
  assert.equal(result.ok, false);
  assert.ok(result.failures.some(item => /binary/.test(item)));
  assert.ok(result.failures.some(item => /feature parity/.test(item)));
});

test('short runs and missing evidence fail', () => {
  const value = fixture();
  value.certification.evidence.endedAt = '2026-01-02T00:00:00.000Z';
  value.certification.evidence.environments = ['ubuntu-24.04-x11'];
  const result = validateCertification(value.certification, {
    parity: value.parity,
    ...value.options,
  });
  assert.equal(result.ok, false);
  assert.ok(result.failures.some(item => /168h/.test(item)));
  assert.ok(result.failures.some(item => /missing environment/.test(item)));
});
