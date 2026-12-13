import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';

void main() {
  test('reads status, config and settings through the shared client', () async {
    final client = MockClient((request) async {
      final body = switch (request.url.path) {
        '/api/status' => <String, dynamic>{
            'ok': true,
            'port': 8787,
            'uptimeSec': 12,
            'provider': 'deepseek',
            'model': 'deepseek-flash',
            'bridge': <String, dynamic>{
              'online': true,
              'lastSeenSec': 2,
              'uia': true,
              'listener': true,
            },
            'wechat': <String, dynamic>{'online': true},
          },
        '/api/config' => <String, dynamic>{
            'ok': true,
            'config': <String, dynamic>{
              'deepseek': <String, dynamic>{'temperature': 0.95},
            },
          },
        '/api/settings' => <String, dynamic>{
            'ok': true,
            'provider': 'deepseek',
            'model': 'deepseek-flash',
          },
        _ => <String, dynamic>{'ok': true},
      };
      return Response(
        jsonEncode(body),
        200,
        headers: const <String, String>{
          'content-type': 'application/json; charset=utf-8',
        },
      );
    });
    final api = LauncherApi(client: client);
    addTearDown(api.close);

    final status = await api.status();
    final config = await api.config();
    final settings = await api.settings();

    expect(status.nodeUp, isTrue);
    expect(status.nodeReady, isTrue);
    expect(status.bridgeOnline, isTrue);
    expect(status.wechatOnline, isTrue);
    expect(config['config'], isA<Map<String, dynamic>>());
    expect(settings['provider'], 'deepseek');
  });

  test('surfaces non-json and server errors', () async {
    final client = MockClient((request) async {
      return Response('<html>bad gateway</html>', 502);
    });
    final api = LauncherApi(client: client);
    addTearDown(api.close);

    await expectLater(
      api.config(),
      throwsA(isA<LauncherApiException>()),
    );
  });
}
