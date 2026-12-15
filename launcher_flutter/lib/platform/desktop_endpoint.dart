import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

/// Connection material for a launcher-managed desktop kernel.
class DesktopEndpoint {
  DesktopEndpoint({
    required this.path,
    required this.key,
    required this.pid,
    this.privateDirectory,
  });

  static const String pipeEnvironment = 'WHALE_DESKTOP_PIPE';
  static const String keyEnvironment = 'WHALE_DESKTOP_KEY';
  static const String pidEnvironment = 'WHALE_DESKTOP_PID';
  static const String windowsArgument = '--desktop-pipe';
  static const String macosArgument = '--desktop-ipc';
  static const int maxUnixSocketBytes = 103;
  static const String _windowsPipePrefix = r'\\.\pipe\whale-';

  static bool validUnixPath(String value) =>
      value.startsWith('/') &&
      value.endsWith('/kernel.sock') &&
      !value.contains('\x00') &&
      p.posix.normalize(value) == value &&
      utf8.encode(value).length <= maxUnixSocketBytes;

  final String path;
  final String key;
  final int pid;
  final String? privateDirectory;

  Map<String, String> get kernelEnvironment => <String, String>{
        pipeEnvironment: path,
        keyEnvironment: key,
      };

  Map<String, String> get clientEnvironment => <String, String>{
        ...kernelEnvironment,
        pidEnvironment: '$pid',
      };

  DesktopEndpoint withPid(int value) => DesktopEndpoint(
        path: path,
        key: key,
        pid: value,
        privateDirectory: privateDirectory,
      );

  factory DesktopEndpoint.windows({int pid = 0, Random? random}) {
    final source = random ?? Random.secure();
    return DesktopEndpoint(
      path: '$_windowsPipePrefix${_hex(source, 16)}',
      key: _hex(source, 32),
      pid: pid,
    );
  }

  static Future<DesktopEndpoint> macos({int pid = 0, Random? random}) async {
    final source = random ?? Random.secure();
    final created = await Directory.systemTemp.createTemp('whale-');
    String privateDirectory;
    try {
      privateDirectory = await created.resolveSymbolicLinks();
    } catch (_) {
      await _deleteEmptyDirectory(created);
      throw StateError('无法解析桌面通信临时目录。');
    }
    final socketPath = p.join(privateDirectory, 'kernel.sock');
    if (utf8.encode(socketPath).length > maxUnixSocketBytes) {
      await _deleteEmptyDirectory(Directory(privateDirectory));
      throw StateError('桌面通信地址超过系统长度限制。');
    }
    return DesktopEndpoint(
      path: socketPath,
      key: _hex(source, 32),
      pid: pid,
      privateDirectory: privateDirectory,
    );
  }

  /// Removes only this endpoint's socket and its private directory when empty.
  Future<void> dispose() async {
    final directory = privateDirectory;
    if (directory == null || p.dirname(path) != directory) return;
    try {
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type == FileSystemEntityType.unixDomainSock) {
        await File(path).delete();
      }
    } on FileSystemException {
      // The kernel normally removes its own socket; cleanup is best effort.
    }
    await _deleteEmptyDirectory(Directory(directory));
  }

  static Future<void> _deleteEmptyDirectory(Directory directory) async {
    try {
      if (await directory.exists()) await directory.delete();
    } on FileSystemException {
      // A non-empty directory belongs to someone else or the kernel still runs.
    }
  }

  static String _hex(Random source, int byteCount) {
    final output = StringBuffer();
    for (var index = 0; index < byteCount; index++) {
      output.write(source.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return output.toString();
  }
}
