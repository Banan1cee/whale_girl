import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/theme/theme_persona_service.dart';

class _Api extends LauncherApi {
  int reads = 0;
  final writes = <Map<String, dynamic>>[];
  Completer<void>? waiting;
  bool success = true;

  @override
  Future<Map<String, dynamic>> personPresets() async {
    reads++;
    await waiting?.future;
    return {
      'presets': [
        {'id': 'user:quiet', 'name': '安静', 'customPrompt': 'private text'},
        {'id': 'builtin', 'name': '默认', 'wxid': 'private account'},
        {'name': 'malformed'},
      ],
      'config': {'apiKey': 'private token'},
    };
  }

  @override
  Future<LauncherApiResult> post(String path, Object? body,
      {int? timeoutSeconds}) async {
    expect(path, '/api/persona/preset');
    writes.add(Map<String, dynamic>.from(body! as Map));
    return LauncherApiResult(ok: success, data: {});
  }
}

void main() {
  late _Api api;
  late ThemePersonaService service;
  late Set<String> permissions;
  late bool active;
  setUp(() {
    api = _Api();
    permissions = {'persona.read', 'persona.write'};
    active = true;
    service = ThemePersonaService(
        api: api, hasPermission: permissions.contains, isActive: () => active);
  });
  tearDown(() => api.close());
  Matcher code(String value) =>
      isA<LauncherApiException>().having((error) => error.code, 'code', value);

  test('list projects labels without persona body or sensitive config',
      () async {
    final result = await service.list();
    expect(result, [
      {'id': 'user:quiet', 'name': '安静'},
      {'id': 'builtin', 'name': '默认'},
    ]);
    expect(result.toString(), isNot(contains('private')));
  });
  test('permission rejection performs no API operations', () async {
    permissions.clear();
    await expectLater(service.list(), throwsA(code('PERMISSION_DENIED')));
    await expectLater(
        service.select('builtin'), throwsA(code('PERMISSION_DENIED')));
    expect(api.reads, 0);
    expect(api.writes, isEmpty);
  });
  test('selection uses existing preset API with id only', () async {
    permissions.remove('persona.read');
    await service.select('user:quiet');
    expect(api.writes, [
      {'id': 'user:quiet'}
    ]);
  });
  test('unknown preset cannot mutate persona', () async {
    await expectLater(
        service.select('unknown'), throwsA(code('INVALID_PARAMS')));
    expect(api.writes, isEmpty);
  });
  test('late preset list cannot write after theme is replaced', () async {
    api.waiting = Completer<void>();
    final pending = service.select('builtin');
    active = false;
    api.waiting!.complete();
    await expectLater(pending, throwsA(code('THEME_INACTIVE')));
    expect(api.writes, isEmpty);
  });
  test('API rejection does not expose its response body', () async {
    api.success = false;
    await expectLater(
        service.select('builtin'), throwsA(code('PERSONA_OPERATION_FAILED')));
  });
}
