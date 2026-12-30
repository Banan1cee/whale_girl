import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/theme/theme_bridge.dart';
import 'package:whale_launcher/app/theme/theme_settings_fields.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/data/theme/theme_features.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late LauncherAppController controller;
  late List<Object?> writes;
  late List<LauncherPage> changed;
  late bool allowed, active;
  late int reads, confirms;
  const permissions = [
    'features.embed',
    'settings.fields.read',
    'settings.fields.write'
  ];
  setUp(() {
    writes = [];
    changed = [];
    allowed = true;
    active = true;
    reads = 0;
    confirms = 0;
    controller = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path),
        api: LauncherApi(client: MockClient((req) async {
          if (req.method == 'POST') {
            writes.add(jsonDecode(req.body));
          } else {
            reads++;
          }
          return http.Response(
              jsonEncode({
                'ok': true,
                'config': {
                  'deepseek': {'temperature': .6, 'apiKey': 'private'},
                  'wechat': {'dbDir': 'private'},
                  'group': {'cooldownSec': 20, 'freeChatChance': 'private'}
                }
              }),
              200,
              headers: {'content-type': 'application/json'});
        })));
  });
  tearDown(() => controller.dispose());
  ThemeBridge make(
          {List<String> grants = permissions,
          bool staged = false,
          bool expire = false}) =>
      ThemeBridge(controller,
          isActive: () => active,
          onFeatureChanged: (page) async => changed.add(page),
          openNative: (_) => fail('bypass'),
          initializationOnly: staged,
          initializationPackage:
              LauncherThemePackage.parse(utf8.encode(jsonEncode({
            'schema': 1,
            'name': 'Fields',
            'id': 'test-fields',
            'permissions': grants,
            'metrics': {'corner': 8}
          }))),
          confirmFieldPatch: (changes) async {
            confirms++;
            expect(changes.values.first, contains('→'));
            if (expire) active = false;
            return allowed;
          },
          presentFeature: (view, isCurrent) async =>
              isCurrent() ? null : 'THEME_INACTIVE');
  Future<Map<String, Object?>> call(ThemeBridge bridge, String method,
          [Map<String, Object?> p = const {}]) =>
      bridge.callAsync({'method': method, 'params': p});

  test('schema exposes every editor and never discloses stored configuration',
      () async {
    final fields = await ThemeSettingsFields.load();
    final result = await call(make(), 'settings.fields');
    final entries = result['result'] as List;
    expect(entries,
        hasLength(fields.schema.groups.expand((g) => g.fields).length));
    expect(entries.every((f) => ThemeFeature.byId.containsKey(f['feature'])),
        true);
    expect(
        entries
            .where((e) => e['kind'] == 'secret')
            .every((e) => e['direct'] == false),
        true);
    expect(reads, 0);
    expect(result.toString(), isNot(contains('private')));
    final values = await call(make(), 'settings.readFields', {
      'paths': [
        'deepseek.temperature',
        'group.cooldownSec',
        'group.freeChatChance'
      ]
    });
    expect(values['result'], {
      'deepseek.temperature': .6,
      'group.cooldownSec': 20,
      'group.freeChatChance': null
    });
    expect(reads, 1);
    expect(values.toString(), isNot(contains('private')));
    expect(
        (await call(make(), 'settings.readFields', {
          'paths': ['wechat.dbDir']
        }))['ok'],
        false);
    expect(reads, 1);
  });

  test(
      'untrusted field requests cannot touch secrets, files, routes or invalid values',
      () async {
    for (final patch in <Map<String, Object?>>[
      {'apiKey': 'test'},
      {'wechat.dbDir': 'tmp'},
      {'server.host': 'localhost'},
      {'group.cooldownSec': -1},
      {'group.cooldownSec': 2.1},
      {'group.cooldownSec': '45'},
      {'deepseek.temperature': double.nan},
      {'voice.enabled': 1},
      {'deepseek.temperature': .5, 'admin.spell': 'test'},
      {'memory.dialogueBudget': 999},
    ]) {
      expect(
          (await call(make(), 'settings.updateFields', {'patch': patch}))['ok'],
          false);
    }
    expect(confirms, 0);
    expect(writes, isEmpty);
    const view = {
      'x': .1,
      'y': .1,
      'width': .85,
      'height': .8,
      'still': true,
      'dark': false,
      'visible': true,
      'id': 'settings.api.chat'
    };
    expect(
        (await call(
            make(), 'features.present', {...view, 'field': 'apiKey'}))['ok'],
        true);
    expect(
        (await call(make(), 'features.present',
            {...view, 'field': 'admin.spell'}))['ok'],
        false);
  });

  test(
      'explicit grants, user approval and current activation are required for every patch',
      () async {
    const data = {
      'patch': {'memory.dialogueBudget': 1200, 'links.enabled': false}
    };
    for (final bridge in [
      make(staged: true),
      make(grants: ['settings.write'])
    ]) {
      expect((await call(bridge, 'settings.updateFields', data))['ok'], false);
    }
    expect(confirms, 0);
    allowed = false;
    expect((await call(make(), 'settings.updateFields', data))['ok'], false);
    expect(writes, isEmpty);
    allowed = true;
    expect((await call(make(), 'settings.updateFields', data))['ok'], true);
    expect(writes, [data]);
    expect(changed, [LauncherPage.settings]);
    expect(
        (await call(make(expire: true), 'settings.updateFields', data))['ok'],
        false);
    expect(writes, [data]);
    expect(changed, [LauncherPage.settings]);
    expect(confirms, 3);
  });
  test('section fields validate grants, channel, types and stale operations',
      () async {
    const grants = [
      ...permissions,
      'features.invoke',
      'reminders.settings.read',
      'reminders.settings.write',
      'stickers.read',
      'stickers.write'
    ];
    final bridge = make(grants: grants);
    const params = {'id': 'reminders.diary'};
    expect((await call(bridge, 'features.fields', params))['ok'], false);
    controller.selectPage(LauncherPage.reminders);
    expect((await call(make(), 'features.fields', params))['ok'], false);
    expect(
        (await call(make(grants: grants, staged: true), 'features.fields',
            params))['ok'],
        false);
    final fields = await call(bridge, 'features.fields', params);
    expect(fields['ok'], true, reason: fields.toString());
    expect((fields['result'] as List).map((item) => item['path']),
        ['diary.enabled', 'diary.sendToOwner', 'diary.time']);
    expect(fields.toString(), isNot(contains('private')));
    for (final patch in [
      {'diary.time': '25:99'},
      {'diary.time': '9:5'},
      {'diary.enabled': 1},
      {'diary.time': '10:00', 'admin.spell': 'other'},
      {'care.enabled': true},
      {'diary.time': '20:00\n'},
      <String, Object?>{},
    ]) {
      expect(
          (await call(
              bridge, 'features.update', {...params, 'patch': patch}))['ok'],
          false);
    }
    expect(confirms, 0);
    const change = {
      ...params,
      'patch': {'diary.time': '20:30', 'diary.enabled': true}
    };
    allowed = false;
    expect((await call(bridge, 'features.update', change))['ok'], false);
    expect(writes, isEmpty);
    allowed = true;
    expect((await call(bridge, 'features.update', change))['ok'], true);
    expect(writes, [
      {'patch': change['patch']}
    ]);
    expect(changed, [LauncherPage.reminders]);
    expect(
        (await call(make(grants: grants, expire: true), 'features.update',
            change))['ok'],
        false);
    expect(writes, hasLength(1));
    active = true;
    controller.selectPage(LauncherPage.stickers);
    expect(
        (await call(bridge, 'features.update', {
          'id': 'stickers.rules',
          'patch': {'sticker.mode': 'strict'}
        }))['ok'],
        true);
    expect(writes.last, {
      'patch': {'sticker.mode': 'strict', 'sticker.fallback': false}
    });
  });
}
