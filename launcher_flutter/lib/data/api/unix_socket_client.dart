import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../../platform/desktop_endpoint.dart';

/// One connection per request. A timeout tears down only this request.
class UnixSocketClient extends http.BaseClient {
  UnixSocketClient({required this.path, required this.key, required this.pid}) {
    if (!DesktopEndpoint.validUnixPath(path) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(key) ||
        pid <= 0) {
      throw ArgumentError('无效的本地会话');
    }
  }

  final String path;
  final String key;
  final int pid;
  final _active = <IOClient>{};
  bool _closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      sendWithTimeout(request, const Duration(seconds: 30));

  Future<http.StreamedResponse> sendWithTimeout(
      http.BaseRequest request, Duration timeout) async {
    if (_closed) throw http.ClientException('本地连接已关闭');
    final address = InternetAddress(path, type: InternetAddressType.unix);
    final client = IOClient(HttpClient()
      ..connectionTimeout = timeout
      ..findProxy = ((_) => 'DIRECT')
      ..connectionFactory = ((_, __, ___) => Socket.startConnect(address, 0)));
    _active.add(client);
    late final Timer timer;
    void finish() {
      timer.cancel();
      if (_active.remove(client)) client.close();
    }

    timer = Timer(timeout, finish);
    try {
      request
        ..followRedirects = false
        ..persistentConnection = false
        ..headers['X-Whale-Desktop-Key'] = key;
      final response = await client.send(request).timeout(timeout);
      Stream<List<int>> read() async* {
        try {
          yield* response.stream;
        } finally {
          finish();
        }
      }

      return http.StreamedResponse(read(), response.statusCode,
          headers: response.headers,
          contentLength: response.contentLength,
          request: request,
          reasonPhrase: response.reasonPhrase,
          persistentConnection: false);
    } catch (_) {
      finish();
      rethrow;
    }
  }

  @override
  void close() {
    _closed = true;
    for (final client in _active.toList()) {
      client.close();
    }
    _active.clear();
  }
}
