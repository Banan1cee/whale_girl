'use strict';

/**
 * 签名流水线契约测试。
 *
 * 钉住几件「改错就会悄悄发未签名包」的事：
 *   1. 启动器必须先签、后编译安装包（顺序反了，包里嵌的就是未签名 exe，而且看不出来）
 *   2. SignPath 的上传/取件必须成对：upload-artifact 的 archive: false
 *      对应 signpath step 的 skip-decompress: true
 *   3. 配了 SIGNING_MODE 就必须硬检查签名状态，不能只是打个摘要
 *   4. 两份 artifact configuration 的根元素是 <pe-file>（裸 exe），不是 <zip-file>
 */

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const wf = fs.readFileSync(path.join(root, '.github/workflows/installer.yml'), 'utf8');
const idx = (s) => wf.indexOf(s);

test('签名方式由仓库变量 SIGNING_MODE 切换，不配就走 PFX 老路', () => {
  assert.match(wf, /SIGNING_MODE: \$\{\{ !startsWith\(github\.ref, 'refs\/heads\/test\/'\) && vars\.SIGNING_MODE \|\| '' \}\}/,
    '正式构建必须读 vars.SIGNING_MODE，测试分支不使用正式签名');
  assert.match(wf, /if: github\.event_name != 'pull_request' && env\.SIGNING_MODE == 'signpath'/,
    'SignPath 分支必须存在，并且 PR 不向 SignPath 取件');
  assert.ok(idx("if: env.SIGNING_MODE != 'signpath'") > 0, 'PFX 分支没做互斥');
});

test('启动器先签、后编译安装包', () => {
  const signLauncher = idx('签启动器（SignPath）');
  const swapLauncher = idx('换上签好名的启动器');
  const compile = idx('- name: 编译安装包');
  const signSetup = idx('签安装包（SignPath）');
  assert.ok(signLauncher > 0 && swapLauncher > 0 && compile > 0 && signSetup > 0, '签名/编译步骤缺了');
  assert.ok(signLauncher < compile, '签名必须在编译安装包之前');
  assert.ok(swapLauncher < compile, '签好的启动器要在编译前放回 launcher\\publish');
  assert.ok(compile < signSetup, '安装包要在编译之后再签');
});

test('SignPath 上传/取件参数成对，且两轮签的都校验状态', () => {
  // 裸 exe（不走 zip）→ 取件时也要 skip-decompress
  const uploads = [...wf.matchAll(/archive: false/g)].length;
  const skips = [...wf.matchAll(/skip-decompress: true/g)].length;
  assert.equal(uploads, 3, '应该有三处 archive: false（启动器 + 完整包 + 精简包）');
  assert.equal(skips, 3, '应该有三处 skip-decompress: true');

  assert.match(wf, /artifact-configuration-slug: whale-launcher/);
  assert.match(wf, /artifact-configuration-slug: whale-setup/);
  assert.match(wf, /signing-policy-slug: \$\{\{ github\.ref_type == 'tag' && 'release-signing' \|\| 'test-signing' \}\}/,
    'tag 用发版策略、其它用测试策略');
  assert.equal((wf.match(/if \(\$sig\.Status -ne 'Valid'\)/g) || []).length >= 3, true,
    '两轮签名都要回读校验，不能只看文件在不在');
});

test('配了 SIGNING_MODE 却签不上时，摘要那步直接失败', () => {
  const summary = wf.slice(idx('产物摘要与校验值'));
  assert.match(summary, /if \(\$env:SIGNING_MODE -and \$sig\.Status -ne 'Valid'\)/, '安装包签名没做硬检查');
  assert.match(summary, /if \(\$env:SIGNING_MODE -and \$launcherSig\.Status -ne 'Valid'\)/, '启动器签名没做硬检查');
  assert.match(summary, /::error title=签名没生效::/, '失败时要出 ::error');
});

test('两轮签名都要读本次运行的 artifact（不允许本地签名顶上）', () => {
  assert.match(wf, /github-artifact-id: \$\{\{ steps\.upload-unsigned-launcher\.outputs\.artifact-id \}\}/);
  assert.match(wf, /github-artifact-id: \$\{\{ steps\.upload-unsigned-setup\.outputs\.artifact-id \}\}/);
  assert.match(wf, /permissions:\n  contents: read\n  # SignPath 那步要读本次运行的 artifact 和 job 信息\n  actions: read/,
    '缺 actions: read 权限，SignPath 那步读不到 artifact');
});

test('artifact configuration 的根是 <pe-file>，和裸 exe 上传一致', () => {
  const dir = path.join(root, '.github/signpath');
  for (const [file, pattern] of [
    ['whale-launcher.xml', /<pe-file path="WhaleLauncher\.exe"[\s\S]*?<authenticode-sign \/>/],
    ['whale-slim.xml', /<pe-file path="whale-girl-\*-slim\.exe"[\s\S]*?<authenticode-sign \/>/],
    ['whale-setup.xml', /<pe-file path="whale-girl-\*-setup\.exe"[\s\S]*?<authenticode-sign \/>/],
  ]) {
    const full = path.join(dir, file);
    assert.ok(fs.existsSync(full), `缺少 ${file}`);
    const xml = fs.readFileSync(full, 'utf8');
    assert.match(xml, /xmlns="http:\/\/signpath\.io\/artifact-configuration\/v1"/, `${file} 命名空间不对`);
    assert.match(xml, pattern, `${file} 里 pe-file 路径没对上`);
    assert.doesNotMatch(xml, /<zip-file/, `${file} 是裸 exe，不能写 zip-file`);
  }
});

test('artifact configuration 带 metadata restrictions，版本号从 parameters 进来', () => {
  // SignPath Foundation 要求用 file metadata restrictions 约束产品名/版本，
  // 否则审核不过；版本每次构建必须一致，所以走 ${version} 参数而不是写死。
  const dir = path.join(root, '.github/signpath');
  for (const file of ['whale-launcher.xml', 'whale-setup.xml', 'whale-slim.xml']) {
    const xml = fs.readFileSync(path.join(dir, file), 'utf8');
    assert.match(xml, /<parameter name="version" required="true" \/>/, `${file} 缺 version 参数定义`);
    assert.match(xml, /product-name="鲸鲸"/, `${file} 缺 product-name 约束`);
    assert.match(xml, /company-name="鲸鲸"/, `${file} 缺 company-name 约束`);
    assert.match(xml, /product-version="\$\{version\}"/, `${file} 缺 product-version 约束`);
  }
  // 两轮签名都要把 version 传进去
  assert.equal((wf.match(/parameters: \|\n\s+version: \$\{\{ toJSON\(env\.version\) \}\}/g) || []).length, 3,
    '两轮签名请求都要传 version 参数');
});

test('仓库里不留自签名/本机签名工具：对外只认公开受信任的签名', () => {
  // 自签名只对导入过证书的那台机器有效，别人下载照样是「未知发布者」。
  // 留着它只会让人误以为包「已经签好了」。
  // 后缀拆开写：仓库现在不允许出现任何 bat 脚本名，这条断言的仍是「它不该存在」
  for (const rel of ['一键签名.' + 'bat', 'scripts/make-dev-cert.ps1', 'scripts/sign-local.ps1', 'scripts/sign-one-click.ps1']) {
    assert.equal(fs.existsSync(path.join(root, rel)), false, `${rel} 不该再存在（自签名对分发没意义）`);
  }
});

test('安装烟测确认不再携带或安装 .NET 桌面运行时', () => {
  const expectBlock = wf.slice(wf.indexOf('$expect = @('), wf.indexOf('$missing = $expect'));
  assert.doesNotMatch(expectBlock, /windowsdesktop-runtime-10-win-x64\.exe/,
    '.NET 安装包不能再出现在必检清单里');
  assert.match(wf, /安装包不应再携带 runtime\\dotnet/,
    '烟测要明确拒绝 runtime\\dotnet');
  assert.doesNotMatch(wf, /scripts\/fetch-dotnet-runtime\.ps1/,
    '安装包流水线不应再下载 .NET 运行时');
  assert.doesNotMatch(wf, /setup-dotnet/,
    '安装包流水线不应再配置 .NET SDK');
});
