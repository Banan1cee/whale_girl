import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'windows_phone_pipe.dart';

const int phoneControlMaxRequestBytes = 8 * 1024 * 1024;
const int phoneControlUnauthenticatedBytes = 150 * 1024;

class PhoneControlInUse extends StateError {
  PhoneControlInUse() : super('此安装目录的控制通道已由另一个启动器持有');
}

class PhoneControl {
  PhoneControl(this.root, this.dispatch, {String? localAppData})
      : _local = localAppData ?? Platform.environment['LOCALAPPDATA'];

  final String root;
  final Future<Map<String, dynamic>> Function(String, Map<String, dynamic>)
      dispatch;
  final String? _local;
  WindowsPhonePipe? _server;
  RandomAccessFile? _lock;
  File? _file;
  late String _secret;
  late String _pipe;
  Future<void>? _starting;
  Future<void>? _disposing;

  Future<void> start() {
    if (_disposing != null) throw StateError('控制通道已关闭');
    return _starting ??= _start();
  }

  static String _id(String path) => sha256
      .convert(utf8.encode(p
          .normalize(p.absolute(path))
          .replaceFirst(RegExp(r'[\\/]+$'), '')
          .toUpperCase()))
      .toString()
      .toUpperCase();

  Future<void> _start() async {
    if (!Platform.isWindows) return;
    final local = _local;
    if (local == null || !p.isAbsolute(local)) throw StateError('无法定位用户本地数据目录');
    final id = _id(root);
    final directory = Directory(p.join(local, 'WhaleGirlRemoteConsole'));
    await directory.create(recursive: true);

    // 同一安装目录的长短路径共享锁。锁文件保持原位，避免删锁再建造成两个持有者；
    // 进程异常退出时 Windows 会释放锁，下次启动可替换过期登记。
    final lockId = _id(await Directory(root).resolveSymbolicLinks());
    final lock = await File(p.join(directory.path, 'launcher-$lockId.lock'))
        .open(mode: FileMode.append);
    try {
      await lock.lock(FileLock.exclusive, 0, 1);
    } on FileSystemException catch (error) {
      await lock.close();
      if (error.osError?.errorCode == 33) {
        throw PhoneControlInUse();
      }
      rethrow;
    }
    _lock = lock;
    final file = File(p.join(directory.path, 'launcher-$id.json'));
    final temp = File('${file.path}.$pid.tmp');
    try {
      final random = Random.secure();
      String hex(int bytes) => List.generate(bytes,
              (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'))
          .join()
          .toUpperCase();
      _secret = hex(32);
      _pipe = 'whale-launcher-$id-${hex(16)}';
      _server = await WindowsPhonePipe.listen(_pipe, _accept);
      await temp.writeAsString(jsonEncode({'pipe': _pipe, 'key': _secret}),
          flush: true);
      await temp.rename(file.path);
      _file = file;
    } catch (_) {
      try {
        if (await temp.exists()) await temp.delete();
      } on FileSystemException {
        // 清理失败不掩盖最初的登记错误。
      }
      await _release();
      rethrow;
    }
  }

  Future<Map<String, dynamic>?> _readFrame(WindowsPhoneClient client) async {
    final builder = BytesBuilder(copy: false);
    final secretBytes = utf8.encode(_secret);
    final prefix = <int>[];
    var authenticated = false;
    while (true) {
      final chunk = await client.read();
      final newline = chunk.indexOf(10);
      final part =
          newline < 0 ? chunk : Uint8List.sublistView(chunk, 0, newline + 1);
      if (!authenticated) {
        final needed = secretBytes.length + 1 - prefix.length;
        prefix.addAll(part.take(needed));
        if (prefix.length == secretBytes.length + 1) {
          var difference = prefix[secretBytes.length] ^ 0x20;
          for (var i = 0; i < secretBytes.length; i++) {
            difference |= prefix[i] ^ secretBytes[i];
          }
          if (difference != 0) return null;
          authenticated = true;
        }
      }
      final limit = authenticated
          ? phoneControlMaxRequestBytes
          : phoneControlUnauthenticatedBytes;
      if (builder.length + part.length > limit) return null;
      builder.add(part);
      if (newline < 0) continue;
      if (!authenticated || builder.length < secretBytes.length + 2) {
        return null;
      }
      final bytes = builder.takeBytes();
      final request = jsonDecode(utf8.decode(Uint8List.sublistView(
          bytes, secretBytes.length + 1, bytes.length - 1)));
      if (request is! Map<String, dynamic> || request['action'] is! String) {
        return null;
      }
      return request;
    }
  }

  Future<void> _accept(WindowsPhoneClient client) async {
    try {
      final request =
          await _readFrame(client).timeout(const Duration(seconds: 5));
      if (request == null || _disposing != null) return;
      final raw = request['payload'];
      final payload = raw is Map<String, dynamic> ? raw : <String, dynamic>{};
      Map<String, dynamic> response;
      try {
        response = await dispatch(request['action'] as String, payload)
            .timeout(const Duration(seconds: 120));
      } catch (_) {
        response = {'ok': false, 'error': '启动器未能完成操作，请查看诊断。'};
      }
      if (_disposing != null) return;
      await client
          .write(utf8.encode(jsonEncode(response)))
          .timeout(const Duration(seconds: 40));
    } on FormatException {
      // 无效帧和未认证连接均不返回任何内容。
    } on TimeoutException {
      // 管道层在连接处理结束后取消未完成的读写。
    }
  }

  Future<void> dispose() => _disposing ??= _dispose();

  Future<void> _dispose() async {
    if (_file == null) {
      try {
        await _starting;
      } catch (_) {
        // 启动失败已释放任何取得的锁，不触碰其他窗口的登记。
        return;
      }
    }
    await _release();
  }

  Future<void> _release() async {
    try {
      // 关闭窗口后进程可能立即退出。持锁同步撤销已发布的登记，再等待管道取消。
      final file = _file;
      if (file != null) {
        final raw = jsonDecode(file.readAsStringSync());
        if (raw is Map && raw['key'] == _secret && raw['pipe'] == _pipe) {
          file.deleteSync();
        }
      }
    } on FileSystemException {
      // 登记已被替换或移除时保留现场。
    } on FormatException {
      // 无法确认所有权时不删除登记。
    } finally {
      try {
        await _server?.close();
      } finally {
        await _lock?.close();
      }
    }
  }
}
