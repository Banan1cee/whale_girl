import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/api/unix_socket_client.dart';

void main() {
  test('Unix socket 将鉴权、二进制和状态码送到同一个本地服务', () async {
    final dir = await Directory.systemTemp.createTemp('whale-');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/kernel.sock';
    final server = await HttpServer.bind(
        InternetAddress(path, type: InternetAddressType.unix), 0);
    addTearDown(() => server.close(force: true));
    final key = 'b' * 64;
    final client = UnixSocketClient(path: path, key: key, pid: pid);
    addTearDown(client.close);
    var count = 0;
    server.listen((request) async {
      count++;
      expect(request.headers.value('x-whale-desktop-key'), key);
      expect(request.uri.path, '/api/upload');
      await request.drain<void>();
      request.response.statusCode = 201;
      request.response.add([0, 128, 255]);
      await request.response.close();
    });
    final reply = await client.post(Uri.parse('http://localhost/api/upload'),
        body: List<int>.filled(2 * 1024 * 1024, 1));
    expect(reply.statusCode, 201);
    expect(reply.bodyBytes, [0, 128, 255]);
    expect(count, 1);
  }, skip: !(Platform.isLinux || Platform.isMacOS));
}
