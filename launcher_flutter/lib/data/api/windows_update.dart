import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'launcher_update.dart';

class WindowsUpdate {
  WindowsUpdate(this.release, this.client, {this.log, this.cancelled});
  final void Function(String)? log;
  final bool Function()? cancelled;
  final LauncherUpdate release;
  final http.Client client;

  String get name => 'whale-girl-${release.version}-setup.exe';

  static String? checksum(String raw, String filename) {
    final hashes = <String>{};
    for (final line in const LineSplitter().convert(raw)) {
      final match =
          RegExp(r'^([a-fA-F0-9]{64})\s+\*?(.+)$').firstMatch(line.trim());
      if (match != null && match[2] == filename) {
        hashes.add(match[1]!.toLowerCase());
      }
    }
    return hashes.length == 1 ? hashes.single : null;
  }

  static Future<bool> canReuseRuntime(String root, String id) async {
    final sha256Pattern = RegExp(r'^[a-f0-9]{64}$');
    if (!sha256Pattern.hasMatch(id)) return false;
    final runtime = p.join(root, 'runtime');
    try {
      if (await File(p.join(runtime, 'runtime-id.txt')).readAsString() != id) {
        return false;
      }
      final metadata = jsonDecode(
          await File(p.join(runtime, 'manifest.json')).readAsString());
      if (metadata is! Map<String, dynamic>) return false;
      final binaries = {
        'node': 'node.exe',
        'python': p.join('python', 'python.exe'),
      };
      // 老运行库没有独立 FFmpeg。新清单须与精简安装器的固定路径一致，不按清单拼接任意路径。
      if (metadata.containsKey('ffmpeg')) {
        final ffmpeg = metadata['ffmpeg'];
        if (ffmpeg is! Map ||
            ffmpeg['path'] != 'runtime/ffmpeg/bin/ffmpeg.exe') {
          return false;
        }
        binaries['ffmpeg'] = p.join('ffmpeg', 'bin', 'ffmpeg.exe');
      }
      for (final entry in binaries.entries) {
        final expected = metadata[entry.key]['sha256'];
        if (expected is! String || !sha256Pattern.hasMatch(expected)) {
          return false;
        }
        final file = File(p.join(runtime, entry.value));
        final digest = await sha256.bind(file.openRead()).first;
        if (digest.toString() != expected) return false;
      }
      return await File(p.join(runtime, 'python', 'python312.zip')).exists() &&
          await File(p.join(runtime, 'python', 'Lib', 'site-packages',
                  'wechatauto', '__init__.py'))
              .exists();
    } catch (_) {
      return false;
    }
  }

  void _checkActive() {
    if (cancelled?.call() == true) throw const FormatException('下载已取消');
  }

  Future<http.StreamedResponse> _open(String url, {int offset = 0}) async {
    _checkActive();
    final abort = Completer<void>();
    final request = http.AbortableRequest('GET', Uri.parse(url),
        abortTrigger: abort.future);
    request.headers['Accept-Encoding'] = 'identity';
    if (offset > 0) request.headers['Range'] = 'bytes=$offset-';
    final response = await client.send(request).timeout(
      const Duration(seconds: 12),
      onTimeout: () {
        abort.complete();
        throw TimeoutException('连接超时');
      },
    );
    if (response.statusCode != 200 &&
        !(offset > 0 && response.statusCode == 206)) {
      await response.stream.listen(null).cancel();
      throw HttpException('HTTP ${response.statusCode}');
    }
    return response;
  }

  // 诊断信息只包含已知来源和错误类别，不记录下载签名、临时路径或响应内容。
  static String _reason(Exception error) {
    if (error is TimeoutException) return '下载超时';
    if (error is HttpException &&
        RegExp(r'^HTTP \d{3}$').hasMatch(error.message)) {
      return error.message;
    }
    if (error is HandshakeException) return '安全连接失败';
    if (error is FormatException) return '校验清单格式错误';
    return '连接失败或传输中断';
  }

  Future<String> _readSums(String base) async {
    final response = await _open('$base/SHA256SUMS.txt');
    final bytes = <int>[];
    await for (final chunk
        in response.stream.timeout(const Duration(seconds: 8))) {
      _checkActive();
      if (bytes.length + chunk.length > 65536) {
        throw const FormatException('校验清单过大');
      }
      bytes.addAll(chunk);
    }
    return utf8.decode(bytes);
  }

  Future<String> _officialSums(String base) async {
    try {
      return await _readSums(base);
    } on Exception catch (error) {
      _checkActive();
      // 老标签通常没有同版包，遇到临时错误先重试本次发布的校验清单。
      final transient = error is HttpException
          ? RegExp(r'^HTTP (408|5\d\d)$').hasMatch(error.message)
          : error is TimeoutException ||
              error is SocketException ||
              error is http.ClientException;
      if (!transient) rethrow;
      log?.call('官方校验清单：${_reason(error)}，重试一次');
      await Future<void>.delayed(const Duration(milliseconds: 500));
      return _readSums(base);
    }
  }

  Future<File> download(void Function(String) progress,
      {String? root,
      bool forceFull = false,
      void Function()? onFallback}) async {
    if (release.platform != 'windows') throw const FormatException('安装包平台不匹配');
    final version = release.version;
    if (!RegExp(r'^\d{1,9}\.\d{1,9}(?:\.\d{1,9}){0,2}$').hasMatch(version)) {
      throw const FormatException('更新版本无效');
    }
    final reuse = !forceFull &&
        (release.packages.isEmpty || release.packages.containsKey('slim')) &&
        root != null &&
        await canReuseRuntime(root, release.runtimeId);
    progress('正在读取校验清单…');
    String? firstError;
    for (final tag in ['windows-v$version', 'v$version']) {
      final base = '${LauncherUpdate.releases}/download/$tag';
      // 只信任官方固定标签，同一次升级的两个包共用同一份校验清单。
      String sums;
      try {
        sums = await _officialSums(base);
      } on Exception catch (error) {
        _checkActive();
        firstError ??= _reason(error);
        log?.call('官方校验清单 $tag：${_reason(error)}');
        continue;
      }
      final slim = 'whale-girl-$version-slim.exe';
      final slimHash =
          reuse && tag.startsWith('windows-') ? checksum(sums, slim) : null;
      final fullHash = checksum(sums, name);
      if (slimHash == null && fullHash == null) {
        firstError ??= '未找到唯一的官方校验值';
        log?.call('官方校验清单 $tag：缺少安装包校验值或存在冲突');
        continue;
      }
      Directory? dir;
      var keep = false;
      try {
        _checkActive();
        dir = await Directory.systemTemp.createTemp('whale-update-');
        if (slimHash != null) {
          try {
            final file = await _package(dir, base, slim, slimHash, progress);
            keep = true;
            return file;
          } on _SourcesExhausted catch (error) {
            _checkActive();
            // 旧清单可能没有包元数据，仍须由同一官方标签给出唯一的完整包摘要。
            if (fullHash == null ||
                (release.packages.isNotEmpty &&
                    !release.packages.containsKey('full'))) {
              throw FormatException(error.message);
            }
            log?.call('精简包下载失败，切换同版本完整包');
          }
        }
        if (fullHash == null) throw const FormatException('缺少完整包官方校验值');
        if (reuse) {
          _checkActive();
          onFallback?.call();
          progress('精简包不可用，正在改用完整包…');
        }
        final file = await _package(dir, base, name, fullHash, progress);
        keep = true;
        return file;
      } on _SourcesExhausted catch (error) {
        throw FormatException(error.message);
      } on FileSystemException catch (error) {
        final code = error.osError?.errorCode;
        log?.call('更新文件读写失败，系统错误码 ${code ?? "未知"}');
        throw const FormatException('更新文件读写失败，请检查临时目录权限和磁盘空间。');
      } finally {
        if (!keep && dir != null) {
          try {
            await dir.delete(recursive: true);
          } on FileSystemException {
            log?.call('清理更新临时目录失败');
          }
        }
      }
    }
    _checkActive();
    throw FormatException('无法取得官方校验清单（${firstError ?? "未找到匹配的安装包"}），请打开发布页。');
  }

  Future<File> _package(Directory dir, String base, String filename,
      String hash, void Function(String) progress) async {
    final full = filename == name;
    final label = full ? '完整包' : '精简包';
    final expected = release.packages[full ? 'full' : 'slim'];
    if (expected != null &&
        (expected.sha256 != hash || expected.name != filename)) {
      log?.call('$label · GitHub · 校验清单与版本信息不一致');
      throw const FormatException('安装包与官方校验清单不一致，已停止安装');
    }
    final file = File(p.join(dir.path, filename));
    final failures = <String>{};
    var offset = 0;
    // 保留本次更新中的断点。优先在原站续传，镜像只提供字节。
    const prefixes = [
      '',
      '',
      'https://gh-proxy.com/',
      'https://ghproxy.net/',
      'https://ghfast.top/'
    ];
    for (final (index, prefix) in prefixes.indexed) {
      _checkActive();
      final source = prefix.isEmpty ? 'GitHub' : Uri.parse(prefix).host;
      final action = offset > 0
          ? '续传'
          : index == 0
              ? '下载'
              : '重试';
      progress('正在$action$label（$source）…');
      progress(prefix.isEmpty ? '正在连接官方下载源…' : '正在切换备用下载源…');
      String reason;
      try {
        final response = await _open('$prefix$base/$filename', offset: offset);
        reason = await _receive(response, file, offset, expected?.bytes, hash,
            (received, total) {
          final downloaded = (received / 1048576).toStringAsFixed(1);
          if (total != null && total > 0) {
            progress('正在下载 ${(received * 100 ~/ total).clamp(0, 100)}%'
                '（$downloaded / ${(total / 1048576).toStringAsFixed(1)} MB） · $label · $source');
          } else {
            progress('正在下载 $downloaded MB（总大小未知） · $label · $source');
          }
        });
        _checkActive();
        if (reason.isEmpty) return file;
        // 服务器忽略范围时已从头写入。范围错误或校验失败时丢弃本次内容。
        offset = 0;
      } on FileSystemException {
        rethrow;
      } on FormatException {
        rethrow;
      } on Exception catch (error) {
        _checkActive();
        if (error is! IOException &&
            error is! http.ClientException &&
            error is! TimeoutException) {
          rethrow;
        }
        reason = _reason(error);
        final length = await file.exists() ? await file.length() : 0;
        offset = expected != null &&
                length < expected.bytes &&
                !(error is HttpException && error.message == 'HTTP 416')
            ? length
            : 0;
      }
      if (offset == 0 && await file.exists()) await file.delete();
      failures.add(reason);
      log?.call('$label · $source · $action失败（$reason）');
    }
    if (await file.exists()) await file.delete();
    throw _SourcesExhausted('$label下载失败（${failures.join("、")}）。可在浏览器中下载完整包。');
  }

  Future<String> _receive(http.StreamedResponse response, File file, int offset,
      int? expected, String hash, void Function(int, int?) progress) async {
    final append = response.statusCode == 206;
    final length = response.contentLength;
    final start = append ? offset : 0;
    if (append &&
        (expected == null ||
            response.headers['content-range'] !=
                'bytes $start-${expected - 1}/$expected')) {
      await response.stream.listen(null).cancel();
      return '续传范围不匹配';
    }
    const limit = 1024 * 1024 * 1024;
    final total = expected ?? length;
    if ((total != null && total > limit) ||
        (length != null && expected != null && start + length != expected)) {
      await response.stream.listen(null).cancel();
      return '安装包大小不匹配';
    }
    var received = start;
    var percent = -1;
    final output =
        await file.open(mode: append ? FileMode.append : FileMode.write);
    try {
      await for (final chunk
          in response.stream.timeout(const Duration(seconds: 25))) {
        _checkActive();
        received += chunk.length;
        if (received > (total ?? limit)) return '安装包大小不匹配';
        await output.writeFrom(chunk);
        final nextPercent =
            total != null && total > 0 ? received * 100 ~/ total : null;
        if (nextPercent == null || nextPercent != percent) {
          percent = nextPercent ?? -1;
          progress(received, total);
        }
      }
    } finally {
      await output.close();
    }
    if (received == 0) return '下载内容为空';
    if (total != null && received < total) {
      // 分块传输也可能提前结束，保留已写入的字节供下一次请求续传。
      throw const HttpException('传输中断');
    }
    _checkActive();
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString() == hash ? '' : 'SHA-256 校验不一致';
  }

  // 由独立进程等待启动器退出并覆盖原目录。路径只通过环境变量传入。
  static Future<void> install(File setup, String root) async {
    final launcher = p.join(root, 'WhaleLauncher.exe');
    if (!Platform.isWindows || !await File(launcher).exists()) {
      throw const FormatException('找不到当前 Windows 安装目录');
    }
    const script = r'''
$ErrorActionPreference = 'Stop'
$parent = Get-Process -Id $env:WHALE_PARENT_PID -ErrorAction SilentlyContinue
if ($parent -and -not $parent.WaitForExit(60000)) { exit 1 }
$target = [IO.Path]::GetDirectoryName($env:WHALE_RESTART_EXE)
try {
  $quote = [char]34
  $options = @('/SILENT','/NORESTART','/CLOSEAPPLICATIONS',('/DIR=' + $quote + $target + $quote))
  $setup = Start-Process -FilePath $env:WHALE_SETUP_EXE -ArgumentList $options -Wait -PassThru
  if ($setup.ExitCode -ne 0) { exit $setup.ExitCode }
} finally {
  if (Test-Path -LiteralPath $env:WHALE_RESTART_EXE) {
    Start-Process -FilePath $env:WHALE_RESTART_EXE -WorkingDirectory $target
  }
  Remove-Item -LiteralPath $env:WHALE_SETUP_EXE -ErrorAction SilentlyContinue
  [IO.Directory]::Delete([IO.Path]::GetDirectoryName($env:WHALE_SETUP_EXE))
}
''';
    final system = Platform.environment['SystemRoot']!;
    await Process.start(
        p.join(
            system, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe'),
        [
          '-NoProfile',
          '-NonInteractive',
          '-WindowStyle',
          'Hidden',
          '-Command',
          script
        ],
        mode: ProcessStartMode.detached,
        environment: {
          'WHALE_PARENT_PID': '$pid',
          'WHALE_SETUP_EXE': setup.path,
          'WHALE_RESTART_EXE': launcher,
        });
  }
}

class _SourcesExhausted implements Exception {
  const _SourcesExhausted(this.message);
  final String message;
}
