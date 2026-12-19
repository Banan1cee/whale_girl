import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/ui/pages/status_page.dart';

void main() {
  test('WeChat status is derived from its own live, verified bridge', () {
    LauncherRuntimeSnapshot read(bool online, bool verified) =>
        LauncherRuntimeSnapshot.fromJson({
          'ok': true,
          'gateways': [
            {
              'platform': 'other',
              'online': true,
              'bridge': {'online': true}
            },
            {
              'platform': 'wechat',
              'bridge': {
                'online': online,
                'accountOk': verified,
                'uia': true,
                'listener': true,
                'lastSeenSec': 0,
              },
              'stats': {'received': 8, 'replied': 6, 'sent': 7, 'failed': 1},
            }
          ]
        });
    final connected = read(true, true);
    expect(connected.wechatOnline, isTrue);
    expect(connected.bridgeUia, isTrue);
    expect(connected.bridgeLastSeenSeconds, 0);
    expect(connected.gatewayStats,
        {'received': 8, 'replied': 6, 'sent': 7, 'failed': 1});
    expect(read(false, true).wechatOnline, isFalse);
    expect(read(true, false).wechatOnline, isFalse);
    expect(LauncherRuntimeSnapshot.fromJson({}).bridgeLastSeenSeconds, -1);
  });

  test('recent activity formats the service timestamp field', () {
    final local = DateTime(2026, 12, 19, 8, 7);
    expect(formatRecentMessageTime(local.millisecondsSinceEpoch), '08:07');
    expect(formatRecentMessageTime(0), '');
  });

  testWidgets('account scan may take 30 seconds, with a specific timeout',
      (tester) async {
    for (final seconds in [11, 30, 40]) {
      final api = LauncherApi(client: MockClient((_) async {
        await Future<void>.delayed(Duration(seconds: seconds));
        return Response('{"ok":true,"refreshed":true}', 200);
      }));
      addTearDown(api.close);
      final reply = api.post('/api/wechat/accounts/refresh', {}).then(
          (r) => r.ok ? 'ok' : 'error',
          onError: (Object e) => e.toString());
      await tester.pump();
      await tester.pump(Duration(seconds: seconds));
      expect(await reply, seconds <= 30 ? equals('ok') : contains('微信账号'));
    }
  });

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
