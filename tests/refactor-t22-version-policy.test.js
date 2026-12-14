'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const root = path.resolve(__dirname, '..');
for (const [version, fileVersion] of [['4.1', '4.1.0.0'], ['4.1.3', '4.1.3.0'], ['4.1.2.1', '4.1.2.1']]) {
  test(`version metadata maps ${version} without adding an extra component`, () => {
    const { versionMetadata } = require('../scripts/version-policy');
    const value = versionMetadata(version, { tag: 'v' + version });
    assert.equal(value.version, version);
    assert.equal(value.fileVersion, fileVersion);
    assert.equal(value.setupName, `whale-girl-${version}-setup.exe`);
    assert.equal(value.sourceName, `whale-girl-${version}.zip`);
    assert.equal(value.fullName, `whale-girl-${version}-full.zip`);
  });
}
test('version mapping rejects invalid, overflow, or mismatched release identities', () => {
  const { versionMetadata } = require('../scripts/version-policy');
  for (const version of ['4', '4.1.2.3.0', '4.x.2', '4.1.-1', '4.1.65536', '4.1.3-alpha']) assert.throws(() => versionMetadata(version));
  assert.throws(() => versionMetadata('4.1.3', { tag: 'v4.1.2' }), /tag|版本/);
});
test('bump arithmetic preserves legacy ordinary style and gives hotfix an explicit fourth field', () => {
  const { bumpVersion } = require('../scripts/version-policy');
  for (const [v, level, expected] of [['3.60', 'minor', '3.61'], ['3.60', 'patch', '3.60.1'],
    ['3.60', 'hotfix', '3.60.0.1'], ['4.1.3', 'hotfix', '4.1.3.1'], ['4.1.3.1', 'hotfix', '4.1.3.2'],
    ['4.1.3.2', 'patch', '4.1.4'], ['4.1.3', 'major', '5.0.0']]) assert.equal(bumpVersion(v, level), expected);
  assert.throws(() => bumpVersion('4.1.3', 'unknown'));
});
test('Windows build workflow uses the shared Flutter release toolchain instead of WPF publishing', () => {
  const workflow = fs.readFileSync(path.join(root, '.github/workflows/build.yml'), 'utf8');
  assert.match(workflow, /scripts\/platform-version\.js/);
  assert.match(workflow, /"version=\$\(\$meta\.version\)"/);
  assert.match(workflow, /FLUTTER_VERSION/);
  assert.match(workflow, /setup-windows-ci\.ps1 -Version \$env:FLUTTER_VERSION/);
  assert.match(workflow, /build-windows\.ps1[\s\S]{0,200}-Version \$env:version[\s\S]{0,100}-Flutter \$env:FLUTTER_BIN/);
  assert.doesNotMatch(workflow, /actions\/setup-dotnet@v4/);
  assert.doesNotMatch(workflow, /dotnet publish/);
  assert.doesNotMatch(workflow, /launcher[\\/]WhaleLauncher\.csproj/);
  assert.doesNotMatch(workflow, /-p:(?:Version|FileVersion|AssemblyVersion|ProductVersion)=/);
});
test('bump CLI arithmetic and writes are exercised only through in-memory filesystem mocks', () => {
  const vm = require('node:vm');
  const source = fs.readFileSync(path.join(root, 'scripts/bump-version.js'), 'utf8');
  const target = path.join(root, 'docs/4.1/CHANGELOG.md');
  const files = new Map([
    [path.join(root, 'package.json'), '{"version":"4.1.2.1"}'],
    [target, '# history\n\n## 4.1.2.1\n\nfixture old notes\n'],
  ]);
  const writes = new Map();
  const fakeFs = {
    existsSync: (file) => files.has(file),
    readdirSync: (directory) => {
      if (directory === path.join(root, 'docs')) return ['4.1'];
      throw Object.assign(new Error('ENOENT'), { code: 'ENOENT' });
    },
    readFileSync: (file) => files.get(file),
    mkdirSync() {},
    writeFileSync: (file, text) => { files.set(file, text); writes.set(file, text); },
  };
  vm.runInNewContext(source, { __dirname: path.join(root, 'scripts'),
    require: (id) => id === 'node:fs' ? fakeFs
      : id === './version-policy' ? require('../scripts/version-policy')
        : id === './changelog' ? require('../scripts/changelog') : require(id),
    process: { argv: ['node', 'bump-version.js', 'fixture change', '--level=hotfix'], exit(code) { throw new Error('unexpected exit ' + code); } },
    console: { log() {}, error() {} } });
  assert.equal(writes.size, 2);
  assert.equal(JSON.parse(writes.get(path.join(root, 'package.json'))).version, '4.1.2.2');
  assert.match(writes.get(target), /^## 4\.1\.2\.2\n/m);
});
test('diagnostics delegates to the existing LocalVersion and native fallback cases remain in the existing project', () => {
  const text = fs.readFileSync(path.join(root, 'launcher/Views/DiagPage.xaml.cs'), 'utf8');
  const method = text.slice(text.indexOf('private string LauncherVersion()'), text.indexOf('private static string SafeOsText'));
  assert.match(method, /UpdateManifestService\.LocalVersion\(_sup\.BaseDir\)/);
  assert.doesNotMatch(method, /Regex\.Match|-alpha|GetName\(\)\.Version/);
  const cases = fs.readFileSync(path.join(root, 'tests/launcher/UpdateChecks/Program.cs'), 'utf8');
  for (const id of ['T22 LocalVersion release', 'T22 LocalVersion development', 'T22 LocalVersion corrupt fallback', 'T22 LocalVersion missing fallback']) assert.ok(cases.includes(id), id);
});
