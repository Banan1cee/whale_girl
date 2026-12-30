import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/theme/theme_bridge.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/data/theme/theme_features.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';

void main() {
  late LauncherAppController host;
  late List<ThemeFeatureViewport?> calls;
  late bool active;

  setUp(() {
    host = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path));
    active = true;
    calls = [];
  });
  tearDown(() => host.dispose());
  ThemeBridge make(
          {bool staged = false, bool granted = true, bool mount = true}) =>
      ThemeBridge(host,
          isActive: () => active,
          openNative: (_) => fail('unexpected bypass'),
          initializationOnly: staged,
          initializationPackage:
              LauncherThemePackage.parse(utf8.encode(jsonEncode({
            'schema': 1,
            'id': 'feature-test',
            'name': 'Feature test',
            'permissions': [if (granted) 'features.embed'],
            'metrics': {'corner': 8},
          }))),
          presentFeature: mount
              ? (view, isCurrent) async {
                  if (!isCurrent()) return 'THEME_INACTIVE';
                  calls.add(view);
                  return null;
                }
              : null);
  Future<Map<String, Object?>> send(ThemeBridge bridge, String name,
          [Map<String, Object?> params = const {}]) =>
      bridge.callAsync({'method': 'features.$name', 'params': params});
  const view = {
    'id': 'persona.knowledge',
    'x': .1,
    'y': .2,
    'width': .8,
    'height': .7,
    'dark': true,
    'still': false,
    'visible': true
  };

  test('command and field permissions require a compatible embedded editor',
      () {
    for (final grant in [
      'features.invoke',
      'settings.fields.read',
      'settings.fields.write',
      'features.embed'
    ]) {
      final pack = LauncherThemePackage.parse(utf8.encode(jsonEncode({
        'schema': 1,
        'id': 'bad-target',
        'name': 'Editor',
        'permissions': [grant],
        'metrics': {'corner': 8},
      })));
      expect(() => host.validateThemeCompatibility(pack),
          throwsA(isA<LauncherThemeException>()),
          reason: grant);
    }
  });

  test('every desktop area has a discoverable feature without user data',
      () async {
    final bridge = make();
    final catalog = (await send(bridge, 'list'))['result'] as List;
    expect(catalog.map((e) => e['id']).toSet(), hasLength(catalog.length));
    expect(catalog.map((e) => e['page']).toSet(),
        LauncherPage.values.map((e) => e.name).toSet());
    for (final item in catalog) {
      expect(item.keys,
          unorderedEquals(['page', 'id', 'label', 'keywords', 'actions']));
      expect(item['id'], startsWith('${item["page"]}.'));
    }
    expect((await send(bridge, 'present', view))['ok'], true);
    expect(calls.single!.feature.id, 'persona.knowledge');
    expect(calls.single!.dark, true);
    expect((await send(bridge, 'dismiss'))['ok'], true);
    expect(calls.last, isNull);
    expect((await send(bridge, 'dismiss', {'silent': true}))['ok'], false);
  });

  test('stale, initializing, unprivileged and unsupported hosts cannot present',
      () async {
    for (final bridge in [
      make(staged: true),
      make(granted: false),
      make(mount: false)
    ]) {
      expect((await send(bridge, 'present', view))['ok'], false);
    }
    active = false;
    expect((await send(make(), 'present', view))['ok'], false);
    expect(calls, isEmpty);
  });

  test('the host only accepts catalog items and finite in-view rectangles',
      () async {
    final bridge = make();
    for (final bad in [
      {'id': 'settings.internal'},
      {'x': -0.1},
      {'width': 1.1},
      {'y': .4},
      {'width': 0},
      {'x': double.nan},
      {'height': double.infinity},
      {'dark': 1},
      {'route': '/api/config'},
      {'visible': null},
      {'accent': 'url(value)'}
    ]) {
      expect((await send(bridge, 'present', {...view, ...bad}))['error'],
          {'code': 'INVALID_PARAMS'},
          reason: bad.toString());
    }
    expect(calls, isEmpty);
  });
}
