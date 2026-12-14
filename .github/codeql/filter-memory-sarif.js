'use strict';

const fs = require('node:fs');

const file = process.argv[2];
const sarif = JSON.parse(fs.readFileSync(file, 'utf8'));
const sourcePath = 'src/memory/hash.js';
const sourceLines = fs.readFileSync(sourcePath, 'utf8').split(/\r?\n/);
const legacyCall = "return crypto.createHash('sha1').update(String(value), 'utf8').digest('hex');";

let excluded = 0;
for (const run of sarif.runs) {
  if (!run.results) continue;
  run.results = run.results.filter((result) => {
    if (result.ruleId !== 'js/weak-cryptographic-algorithm' || result.locations?.length !== 1) return true;
    const location = result.locations[0].physicalLocation;
    if (location?.artifactLocation?.uri !== sourcePath) return true;
    // The digest is a persisted local identifier. New SHA-1 call sites must still be reported.
    if (sourceLines[location.region?.startLine - 1]?.trim() !== legacyCall) return true;
    excluded++;
    return false;
  });
}

fs.writeFileSync(file, `${JSON.stringify(sarif)}\n`);
console.log(`Legacy memory identifier exception: ${excluded} CodeQL result(s)`);
