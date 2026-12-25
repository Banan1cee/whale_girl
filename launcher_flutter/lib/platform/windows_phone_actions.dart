import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;

/// 固定脚本和路径。手机不能指定程序、参数或 PID。
Future<void> runWindowsAction(String root, {int? wechatPid}) async {
  if (!Platform.isWindows) throw StateError('仅支持 Windows');
  final shell = p.join(Platform.environment['SystemRoot']!, 'System32',
      'WindowsPowerShell', 'v1.0', 'powershell.exe');
  final script = wechatPid == null ? _driver : _wechat;
  final process = await Process.start(
      shell, ['-NoProfile', '-NonInteractive', '-Command', script],
      workingDirectory: root, environment: {'WG_EXPECTED_PID': '$wechatPid'});
  final done =
      process.exitCode.timeout(const Duration(seconds: 28), onTimeout: () {
    process.kill();
    throw StateError('操作超时，请在电脑上确认状态');
  });
  final output =
      process.stdout.transform(const Utf8Decoder(allowMalformed: true)).join();
  unawaited(process.stderr.drain<void>());
  final code = await done;
  final message = (await output).trim();
  if (code != 0 || message != 'OK') {
    throw StateError(switch (message) {
      'ambiguous' => '无法唯一确认所选微信，请在电脑上检查登录账号和窗口',
      'signature' => '微信程序签名验证失败，请在电脑上检查安装',
      'driver' => 'VB-CABLE 驱动包不完整或版本不符，请检查安装目录',
      _ => '操作未完成，请到电脑上确认',
    });
  }
}

const _wechat = r'''
$ErrorActionPreference='Stop'
$session=[Diagnostics.Process]::GetCurrentProcess().SessionId
$clients=@(Get-Process -Name Weixin,WeChat -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $session -and $_.MainWindowHandle -ne 0 })
if($clients.Count -ne 1 -or $clients[0].Id -ne [int]$env:WG_EXPECTED_PID){'ambiguous';exit 1}
$client=$clients[0]
$exe=$client.MainModule.FileName
$lock=[IO.File]::OpenRead($exe)
try {
  $sig=Get-AuthenticodeSignature -LiteralPath $exe
  if($sig.Status -ne 'Valid' -or $sig.SignerCertificate.GetNameInfo('SimpleName',$false) -notmatch '^Tencent Technology \(Shenzhen\) Company (Limited|Ltd\.?)$'){'signature';exit 1}
  if($client.HasExited -or -not $client.CloseMainWindow()){'ambiguous';exit 1}
  if(-not $client.WaitForExit(5000)){
    $client.Kill()
    if(-not $client.WaitForExit(5000)){exit 1}
  }
  Start-Process -FilePath $exe -WorkingDirectory ([IO.Path]::GetDirectoryName($exe)) -WindowStyle Hidden
  'OK'
}finally{$lock.Dispose()}
''';

const _driver = r'''
$ErrorActionPreference='Stop'
$dir=Join-Path $PWD ('VB-CABLE'+[char]0x865A+[char]0x62DF+[char]0x58F0+[char]0x5361)
if(-not (Test-Path -LiteralPath $dir)){ $dir=Join-Path $PWD 'runtime\vb-cable' }
$manifest=Join-Path $PWD 'scripts\vb-cable-pack45.json'
if(-not (Test-Path -LiteralPath $manifest)){'driver';exit 1}
$text=[IO.File]::ReadAllText($manifest).Replace([string][char]13,'')
$hash=[Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($text))
if([BitConverter]::ToString($hash).Replace('-','') -ne '4D755DA4AE039B240B04B5599644021C50B41996C70AB40DCE21BF428A7AB40C'){'driver';exit 1}
$locks=@()
try {
  foreach($item in ($text | ConvertFrom-Json).PSObject.Properties){
    $file=Join-Path $dir $item.Name
    if(-not (Test-Path -LiteralPath $file -PathType Leaf)){'driver';exit 1}
    $locks+=[IO.File]::OpenRead($file)
    if((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $item.Value){'driver';exit 1}
  }
  Start-Process -FilePath (Join-Path $dir 'VBCABLE_Setup_x64.exe') -WorkingDirectory $dir -Verb RunAs -WindowStyle Normal
  'OK'
}finally{foreach($lock in $locks){$lock.Dispose()}}
''';
