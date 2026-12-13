import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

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
    final bytes = <int>[];
    StreamSubscription<List<int>>? subscription;
    var handled = false;
    final timer = Timer(const Duration(seconds: 2), () => socket.destroy());
    void close() {
      timer.cancel();
      _clients.remove(socket);
      socket.destroy();
    }

    subscription = socket.listen((chunk) async {
      if (handled) return;
      bytes.addAll(chunk);
      if (bytes.length > 150 * 1024) {
        handled = true;
        close();
        return;
      }
      final end = bytes.indexOf(10);
      if (end < 0) return;
      handled = true;
      timer.cancel();
      subscription?.pause();
      try {
        final line = utf8.decode(bytes.sublist(0, end));
        if (line.length <= 65 || line[64] != ' ') return;
        var difference = 0;
        for (var i = 0; i < 64; i++) {
          difference |= line.codeUnitAt(i) ^ _secret.codeUnitAt(i);
        }
        if (difference != 0) return;
        final request = jsonDecode(line.substring(65));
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
