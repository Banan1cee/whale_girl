import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'launcher_update.dart';
import 'windows_installer.dart';

part 'windows_transfer.dart';

enum UpdateSource {
  automatic('自动测速', ''),
  github('GitHub', ''),
  proxy('gh-proxy.com', 'https://gh-proxy.com/'),
  net('ghproxy.net', 'https://ghproxy.net/'),
  fast('ghfast.top', 'https://ghfast.top/');

  const UpdateSource(this.label, this.prefix);
  final String label, prefix;
}

class WindowsUpdate {
  WindowsUpdate(this.release, this.client,
      {required this.downloads,
      this.log,
      this.cancelled,
      this.source = UpdateSource.automatic,
      this.accelerate = true});
  final Directory downloads;
  final UpdateSource source;
  final bool accelerate;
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

  void _checkActive() {
    if (cancelled?.call() == true) throw const FormatException('下载已取消');
  }

  Future<http.StreamedResponse> _open(String url,
      {int offset = 0,
      int? end,
      Completer<void>? group,
      Duration timeout = const Duration(seconds: 12)}) async {
    _checkActive();
    final abort = group ?? Completer<void>();
    final request = http.AbortableRequest('GET', Uri.parse(url),
        abortTrigger: abort.future);
    request.headers['Accept-Encoding'] = 'identity';
    if (offset > 0 || end != null) {
      request.headers['Range'] = 'bytes=$offset-${end ?? ""}';
    }
    final response = await client.send(request).timeout(
      timeout,
      onTimeout: () {
        if (!abort.isCompleted) abort.complete();
        throw TimeoutException('连接超时');
      },
    );
    if (response.statusCode != 200 &&
        !((offset > 0 || end != null) && response.statusCode == 206)) {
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

  Future<WindowsInstaller> download(void Function(String) progress,
      {String? root,
      bool forceFull = false,
      void Function()? onFallback}) async {
    if (release.platform != 'windows') throw const FormatException('安装包平台不匹配');
    final version = release.version;
    if (!RegExp(r'^\d{1,9}\.\d{1,9}(?:\.\d{1,9}){0,2}$').hasMatch(version)) {
      throw const FormatException('更新版本无效');
    }
    final reuse = !forceFull && root != null && await release.preferSlim(root);
    _checkActive();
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
      try {
        _checkActive();
        if (slimHash != null) {
          try {
            return await _package(base, slim, slimHash, progress);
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
        if (!forceFull && root != null) {
          _checkActive();
          onFallback?.call();
          if (reuse) progress('精简包不可用，正在改用完整包…');
        }
        return await _package(base, name, fullHash, progress);
      } on _SourcesExhausted catch (error) {
        throw FormatException(error.message);
      } on FileSystemException catch (error) {
        final code = error.osError?.errorCode;
        log?.call('更新文件读写失败，系统错误码 ${code ?? "未知"}');
        throw const FormatException('更新文件读写失败，请检查系统下载文件夹权限和磁盘空间。');
      }
    }
    _checkActive();
    throw FormatException('无法取得官方校验清单（${firstError ?? "未找到匹配的安装包"}），请打开发布页。');
  }

  static const _limit = 1024 * 1024 * 1024;

  // 只查找当前版本的固定文件名。不覆盖同名文件，也不追随下载目录里的链接。
  static Iterable<File> _destinations(Directory dir, String name) sync* {
    yield File(p.join(dir.path, name));
    for (var i = 1; i <= 20; i++) {
      yield File(
          p.join(dir.path, '${p.basenameWithoutExtension(name)} ($i).exe'));
    }
  }

  static Future<File?> cached(Directory dir, ReleasePackage expected) =>
      _verifiedFile(dir, expected.name, expected.sha256, expected.bytes);

  static Future<File?> _verifiedFile(
      Directory dir, String name, String digest, int? size) async {
    if (p.basename(name) != name || !name.endsWith('.exe')) {
      return null;
    }
    for (final file in _destinations(dir, name)) {
      try {
        final type = await FileSystemEntity.type(file.path, followLinks: false);
        if (type != FileSystemEntityType.file) continue;
        final length = await file.length();
        if (length < 1 || length > _limit || (size != null && length != size)) {
          continue;
        }
        if ((await sha256.bind(file.openRead()).first).toString() == digest) {
          return file;
        }
      } on FileSystemException {
        // 同名文件可能正在被其他程序写入，跳过它。
      }
    }
    return null;
  }

  Future<WindowsInstaller> _package(String base, String filename, String hash,
      void Function(String) progress) async {
    final full = filename == name;
    final label = full ? '完整包' : '精简包';
    final expected = release.packages[full ? 'full' : 'slim'];
    if (expected != null) {
      if (expected.sha256 != hash ||
          expected.name != filename ||
          expected.bytes <= 0 ||
          expected.bytes > _limit) {
        log?.call('$label · GitHub · 校验清单与版本信息不一致');
        throw const FormatException('安装包与官方校验清单不一致，已停止安装');
      }
    }
    final existing =
        await _verifiedFile(downloads, filename, hash, expected?.bytes);
    _checkActive();
    if (existing != null) {
      progress('已验证下载目录中的$label，无需重复下载。');
      return WindowsInstaller(existing, hash, release.version);
    }
    await downloads.create(recursive: true);
    final staging = await downloads.createTemp('.whale-update-');
    final partial = File(p.join(staging.path, 'download.part'));
    try {
      await _transfer(
          partial, '$base/$filename', label, expected?.bytes, hash, progress);
      _checkActive();
      // 在同一卷内发布校验通过的文件。先独占保留名称，避免覆盖浏览器下载的文件。
      for (final target in _destinations(downloads, filename)) {
        try {
          await target.create(exclusive: true);
        } on PathExistsException {
          continue;
        }
        final saved = await partial.rename(target.path);
        return WindowsInstaller(saved, hash, release.version);
      }
      throw const FormatException('下载目录中有太多同名安装包，请整理后重试。');
    } finally {
      try {
        if (await partial.exists()) await partial.delete();
        await staging.delete();
      } on FileSystemException {
        log?.call('清理未完成的更新下载失败');
      }
    }
  }
}

class _SourcesExhausted implements Exception {
  const _SourcesExhausted(this.message);
  final String message;
}
