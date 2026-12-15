import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

const int phoneControlMaxRequestBytes = 8 * 1024 * 1024;
const int phoneControlUnauthenticatedBytes = 150 * 1024;

/// Matches the existing PhoneControl loopback framing and discovery filename.
class PhoneControl {
  PhoneControl(this.root, this.dispatch);
  final String root;
  final Future<Map<String, dynamic>> Function(String, Map<String, dynamic>)
      dispatch;
  ServerSocket? _server;
  File? _file;
  final Set<Socket> _clients = {};
  late String _secret;

  Future<void> start() async {
    if (!Platform.isWindows) return;
    final local = Platform.environment['LOCALAPPDATA'];
    if (local == null) throw StateError('无法定位用户本地数据目录');
    final id = sha256
        .convert(utf8.encode(p
            .normalize(p.absolute(root))
            .replaceFirst(RegExp(r'[\\/]+$'), '')
            .toUpperCase()))
        .toString()
        .toUpperCase();
    final random = Random.secure();
    _secret = List.generate(
            32, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
    _file = File(p.join(local, 'WhaleGirlRemoteConsole', 'launcher-$id.json'));
    try {
      _server =
          await ServerSocket.bind(InternetAddress.loopbackIPv4, 0, backlog: 4);
      await _file!.parent.create(recursive: true);
      final temp = File('${_file!.path}.$pid.tmp');
      await temp.writeAsString(
          jsonEncode({'port': _server!.port, 'key': _secret}),
          flush: true);
      await temp.rename(_file!.path);
      _server!.listen(_accept);
    } catch (_) {
      await _server?.close();
      rethrow;
    }
  }

  void _accept(Socket socket) {
    _clients.add(socket);
    final builder = BytesBuilder(copy: false);
    final secretBytes = utf8.encode(_secret);
    final prefix = <int>[];
    var totalBytes = 0;
    var authenticated = false;
    StreamSubscription<List<int>>? subscription;
    var handled = false;
    late final Timer timer;
    void close() {
      timer.cancel();
      _clients.remove(socket);
      socket.destroy();
    }

    timer = Timer(const Duration(seconds: 5), close);

    subscription = socket.listen((chunk) async {
      if (handled) return;
      final newline = chunk.indexOf(10);
      final part = newline < 0 ? chunk : chunk.sublist(0, newline + 1);
      if (!authenticated) {
        final needed = secretBytes.length + 1 - prefix.length;
        if (needed > 0) {
          prefix.addAll(part.length <= needed ? part : part.sublist(0, needed));
        }
        if (prefix.length == secretBytes.length + 1) {
          var difference = prefix[secretBytes.length] ^ 0x20;
          for (var i = 0; i < secretBytes.length; i++) {
            difference |= prefix[i] ^ secretBytes[i];
          }
          if (difference != 0) {
            handled = true;
            close();
            return;
          }
          authenticated = true;
        }
      }
      totalBytes += part.length;
      final limit = authenticated
          ? phoneControlMaxRequestBytes
          : phoneControlUnauthenticatedBytes;
      if (totalBytes > limit) {
        handled = true;
        close();
        return;
      }
      builder.add(part);
      if (newline < 0) return;
      handled = true;
      timer.cancel();
      subscription?.pause();
      try {
        if (!authenticated) return;
        final bytes = builder.takeBytes();
        if (bytes.length < secretBytes.length + 2) return;
        final request = jsonDecode(utf8
            .decode(bytes.sublist(secretBytes.length + 1, bytes.length - 1)));
        if (request is! Map<String, dynamic> || request['action'] is! String) {
          return;
        }
        final raw = request['payload'];
        final payload = raw is Map<String, dynamic> ? raw : <String, dynamic>{};
        Map<String, dynamic> response;
        try {
          response = await dispatch(request['action'] as String, payload)
              .timeout(const Duration(seconds: 120));
        } catch (_) {
          response = {'ok': false, 'error': '启动器未能完成操作，请查看诊断。'};
        }
        socket.add(utf8.encode(jsonEncode(response)));
        await socket.flush();
      } catch (_) {
        /* Invalid unauthenticated frames receive no response. */
      } finally {
        await subscription?.cancel();
        close();
      }
    }, onError: (Object _) => close(), onDone: close);
  }

  Future<void> dispose() async {
    await _server?.close();
    for (final client in _clients.toList()) {
      client.destroy();
    }
    try {
      if (_file != null && await _file!.exists()) {
        final raw = jsonDecode(await _file!.readAsString());
        if (raw is Map && raw['key'] == _secret) await _file!.delete();
      }
    } catch (_) {/* A newer launcher may own the discovery file. */}
  }
}
