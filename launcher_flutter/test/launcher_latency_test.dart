import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';

void main() {
  test('closed loopback port falls back promptly for reads and saves',
      () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final url = 'http://127.0.0.1:${server.port}';
    await server.close();
    var saves = 0;
    final api = LauncherApi(
        baseUrl: url,
        localRead: (_) async => {'ok': true},
        localWrite: (_, body) async => {'ok': true, 'saved': ++saves});
    addTearDown(api.close);
    final timer = Stopwatch()..start();
    await api.config();
    await api.patchConfig({'enabled': true});
    expect(saves, 1);
    expect(timer.elapsed, lessThan(const Duration(seconds: 1)));
  });

  test('slow online save is awaited and never duplicated locally', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      await request.drain<void>();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      request.response.write('{"ok":true,"online":true}');
      await request.response.close();
    });
    final api = LauncherApi(
        baseUrl: 'http://127.0.0.1:${server.port}',
        localWrite: (_, body) async => fail('unexpected fallback'));
    addTearDown(api.close);
    expect((await api.patchConfig({}))['online'], true);
  });
}
