import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/api/launcher_update.dart';
import 'package:whale_launcher/data/api/remote_feed.dart';

void main() {
  test('first valid result wins even when another mirror never responds',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final base = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      if (request.uri.path == '/slow') return;
      request.response.write(
          request.uri.path == '/ok' ? '{"latest":"4.10.0","epoch":1}' : 'bad');
      await request.response.close();
    });
    final result = await firstValidFeed(['$base/slow', '$base/bad', '$base/ok'],
            LauncherUpdate.parse, const Duration(seconds: 4))
        .timeout(const Duration(seconds: 1));
    expect(result!.newerThan('4.9.9', 1), true);
    expect(result.newerThan('4.10.0.1', 1), false);
    expect(result.newerThan('4.0.0', 2), false);
    expect(
        await firstValidFeed(
            ['$base/bad'], LauncherUpdate.parse, const Duration(seconds: 1)),
        isNull);
  });
  test('a fast but stale repository copy cannot mask a published update',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final base = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      if (request.uri.path == '/release') {
        await Future<void>.delayed(const Duration(milliseconds: 90));
        request.response.write('{"latest":"4.5.0","epoch":1}');
      } else if (request.uri.path == '/main') {
        request.response.write('{"latest":"4.2.2","epoch":1}');
      } else {
        request.response.statusCode = 503;
      }
      await request.response.close();
    });
    final current =
        await LauncherUpdate.fetch(sources: ['$base/release', '$base/main']);
    expect(current?.version, '4.5.0');
    final fallback =
        await LauncherUpdate.fetch(sources: ['$base/down', '$base/main']);
    expect(fallback?.version, '4.2.2');
  });
  test('update track and selected target must match', () {
    expect(LauncherUpdate.parse('{"latest":"9.1","target":"4.2"}'), isNull);
    expect(LauncherUpdate.parse('{"latest":"4.5","channel":"dev"}'), isNull);
    final value = LauncherUpdate.parse(
        '{"latest":"9.1","brand_latest":"4.2.1","epoch":2,"target":"4.2.1"}')!;
    expect(value.newerThan('4.4.0', 1), true);
    expect(value.newerThan('4.4.0', 2), false);
  });
}
