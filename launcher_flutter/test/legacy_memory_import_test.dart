import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/api/legacy_memory_import.dart';

void main() {
  test('offline auto upgrade validates the maintenance runner result',
      () async {
    var runs = 0;
    final service = LegacyMemoryImport(
      LauncherApi(client: MockClient((_) async {
        fail('offline upgrade must not call the kernel');
      })),
      offlineAutoUpgrade: () async {
        runs++;
        return <String, dynamic>{
          'ok': true,
          'status': 'done',
          'chats': 2,
          'messages': 3,
        };
      },
    );
    final result = await service.autoUpgradeOffline();
    expect(result['status'], 'done');
    expect(result['chats'], 2);
    expect(runs, 1);
  });

  test('legacy import preserves preview/apply/ack boundaries', () async {
    final calls = <String>[];
    final api = LauncherApi(client: MockClient((request) async {
      final key = '${request.method} ${request.url.path}';
      calls.add(key);
      switch (key) {
        case 'GET /api/memory/import/status':
          return http.Response(
              jsonEncode({
                'ok': true,
                'pending': true,
                'plan': {'imported': 2, 'merged': 1, 'messages': 3, 'notes': 4}
              }),
              200);
        case 'POST /api/memory/import':
          expect(jsonDecode(request.body), <String, dynamic>{});
          return http.Response('{"ok":true,"imported":2}', 200);
        case 'POST /api/memory/import/ack':
          expect(jsonDecode(request.body), <String, dynamic>{});
          return http.Response('{"ok":true}', 200);
        default:
          fail('Unexpected route: $key');
      }
    }));
    final service = LegacyMemoryImport(api);
    expect((await service.inspect())['pending'], true);
    expect(calls, ['GET /api/memory/import/status'],
        reason: 'preview or cancellation must never start a conversion');
    expect((await service.apply())['imported'], 2);
    expect(calls.length, 2,
        reason: 'success must not acknowledge before presentation');
    await service.acknowledge();
    expect(calls.last, 'POST /api/memory/import/ack');
  });

  test('failed conversion is surfaced without automatic ack or retry',
      () async {
    var count = 0;
    final service =
        LegacyMemoryImport(LauncherApi(client: MockClient((request) async {
      count++;
      expect(request.url.path, '/api/memory/import');
      return http.Response('{"ok":false,"error":"conversion busy"}', 409);
    })));
    await expectLater(service.apply(), throwsA(isA<LauncherApiException>()));
    expect(count, 1);
  });
}
