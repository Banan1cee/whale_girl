import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

class WindowsInstaller {
  const WindowsInstaller(this.file, this.digest, this.version);
  final File file;
  final String digest, version;

  Future<void> _cancel(Process helper) async {
    helper.kill();
    // 等待 Windows 释放安装包的只读锁，失败后才能立即重试或换包。
    await helper.exitCode
        .timeout(const Duration(seconds: 5), onTimeout: () => -1);
  }

  Future<void> install(String root,
      {required Future<void> Function() onReady}) async {
    final launcher = p.join(root, 'WhaleLauncher.exe');
    final system = Platform.environment['SystemRoot'];
    if (!Platform.isWindows ||
        system == null ||
        !await File(launcher).exists()) {
      throw const FormatException('找不到当前 Windows 安装目录');
    }
    // Windows PowerShell 在脱离控制台时可能根本未运行脚本。保留管道，
    // 直到助手锁定安装包、核对摘要并取得当前进程句柄才允许启动器退出。
    Process? helper;
    try {
      helper = await Process.start(
          p.join(system, 'System32', 'WindowsPowerShell', 'v1.0',
              'powershell.exe'),
          [
            '-NoProfile',
            '-NonInteractive',
            '-WindowStyle',
            'Hidden',
            '-Command',
            _script
          ],
          workingDirectory: system,
          environment: {
            'WHALE_PARENT_PID': '$pid',
            'WHALE_SETUP_EXE': file.absolute.path,
            'WHALE_SETUP_HASH': digest,
            'WHALE_RESTART_EXE': p.absolute(launcher),
            'WHALE_TARGET_VERSION': version,
          });
      unawaited(helper.stderr.drain<void>());
      final ready = await helper.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 30));
      if (ready == 'HASH') throw const FormatException('安装包已变化，请重新校验后再试。');
      if (ready != 'READY') throw const FormatException('安装助手无法读取安装包，请检查下载目录。');
      await helper.stdin.close();
    } catch (error) {
      if (helper != null) await _cancel(helper);
      if (error is FormatException) rethrow;
      throw const FormatException('安装助手未就绪，鲸鲸将保持打开。可以从下载目录手动安装。');
    }
    try {
      await onReady();
    } catch (_) {
      await _cancel(helper);
      throw const FormatException('鲸鲸未能正常退出，请退出后从下载目录手动安装。');
    }
  }

  // 路径只通过环境变量传入。安装器以管理员权限运行，重启仍使用启动器原权限。
  static const _script = r'''
$ErrorActionPreference = 'Stop'
$approved = $false
$lock = $null
try {
  $parent = [Diagnostics.Process]::GetProcessById([int]$env:WHALE_PARENT_PID)
  $null = $parent.Handle
  $target = [IO.Path]::GetDirectoryName($env:WHALE_RESTART_EXE)
  $lock = [IO.File]::Open($env:WHALE_SETUP_EXE, 'Open', 'Read', 'Read')
  $sha = [Security.Cryptography.SHA256]::Create()
  $actual = [BitConverter]::ToString($sha.ComputeHash($lock)).Replace('-', '')
  if ($actual -ne $env:WHALE_SETUP_HASH) {
    [Console]::Out.WriteLine('HASH')
    exit 1
  }
  [Console]::Out.WriteLine('READY')
  $approved = $true
  $reason = '等待鲸鲸退出超时，请先完全退出鲸鲸。'
  if (!$parent.WaitForExit(60000)) { throw 'timeout' }
  $reason = '安装程序未能启动，请确认管理员授权。'
  $start = New-Object Diagnostics.ProcessStartInfo
  $start.FileName = $env:WHALE_SETUP_EXE
  $start.WorkingDirectory = $target
  $start.UseShellExecute = $true
  $start.Verb = 'runas'
  $quote = [char]34
  $start.Arguments = '/SILENT /NORESTART /CLOSEAPPLICATIONS /DIR=' + $quote + $target + $quote
  $setup = [Diagnostics.Process]::Start($start)
  $setup.WaitForExit()
  $reason = '安装未完成，安装程序退出码为 ' + $setup.ExitCode + '。'
  if ($setup.ExitCode -ne 0) { throw 'install' }
  $reason = '原目录中的版本未更新到 ' + $env:WHALE_TARGET_VERSION + '，请确认安装位置。'
  $package = [IO.File]::ReadAllText([IO.Path]::Combine($target, 'package.json')) | ConvertFrom-Json
  if ($package.version -ne $env:WHALE_TARGET_VERSION) { throw 'version' }
  $reason = '更新已安装，请手动打开鲸鲸。'
  $restart = New-Object Diagnostics.ProcessStartInfo
  $restart.FileName = $env:WHALE_RESTART_EXE
  $restart.WorkingDirectory = $target
  $null = [Diagnostics.Process]::Start($restart)
} catch {
  if (!$approved) {
    [Console]::Out.WriteLine('FAILED')
  } else {
    if ($_.Exception.GetBaseException().NativeErrorCode -eq 1223) { $reason = '已取消管理员授权，更新未安装。' }
    Add-Type -AssemblyName System.Windows.Forms
    $message = $reason + [Environment]::NewLine + '已保留安装包，可在下载目录重试。' + [Environment]::NewLine + $env:WHALE_SETUP_EXE
    $null = [Windows.Forms.MessageBox]::Show($message, '鲸鲸更新')
  }
  exit 1
} finally {
  if ($lock) { $lock.Dispose() }
}
''';
}
