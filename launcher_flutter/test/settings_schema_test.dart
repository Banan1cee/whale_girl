import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/data/config/settings_schema.dart';

void main() {
  test('the bundled Flutter schema exposes every expected group', () {
    final file = File('assets/config/windows-settings.json');
    expect(file.existsSync(), isTrue);
    final json = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    final schema = LauncherSettingsSchema.fromJson(json);

    expect(schema.groups, hasLength(11));
    expect(schema.groupsInSection('api'), hasLength(4));
    expect(schema.groupsInSection('advanced'), hasLength(5));
    expect(schema.group('admin')?.fields, hasLength(2));
    expect(schema.group('appearance')?.fields, hasLength(11));
    final paths = schema.groups
        .expand((group) => group.fields)
        .map((field) => field.path)
        .toList();
    expect(paths.toSet(), hasLength(paths.length));
    expect(paths.every((path) => path.trim().isNotEmpty), isTrue);

    final chat = schema.group('api.chat');
    expect(chat, isNotNull);
    expect(
      chat!.fields.map((field) => field.path),
      containsAll(<String>[
        'provider',
        'baseUrl',
        'model',
        'apiKey',
        'thinking',
      ]),
    );
  });

  test('appearance config reads old values and survives reloading after save',
      () async {
    final root = await Directory.systemTemp.createTemp('whale-ui-settings-');
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/launcher-ui.json');
    await file.writeAsString(jsonEncode({
      'theme': 'LIGHT',
      'backdropOpacity': 2,
      'backdropBlur': 'invalid',
      'futureField': 'preserve me',
    }));

    final store = LauncherUiConfigStore(file.path);
    final config = await store.load();
    expect(config.theme, 'light');
    expect(config.backdropOpacity, 1);
    expect(config.backdropBlur, const LauncherUiConfig().backdropBlur);
    expect(config.monet, const LauncherUiConfig().monet);

    final updated = config.copyWith(backdropBlur: 24, monet: false);
    await store.save(updated);
    final reopened = await LauncherUiConfigStore(file.path).load();
    expect(reopened.toJson(), updated.toJson());
    expect(jsonDecode(await file.readAsString())['futureField'], 'preserve me');
  });
}
