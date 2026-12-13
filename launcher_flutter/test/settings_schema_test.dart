import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/config/settings_schema.dart';

void main() {
  test('WPF settings export exposes every expected group', () {
    final file = File('assets/config/windows-settings.json');
    expect(file.existsSync(), isTrue);
    final json = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    final schema = LauncherSettingsSchema.fromJson(json);

    expect(schema.groups, hasLength(11));
    expect(schema.groupsInSection('api'), hasLength(4));
    expect(schema.groupsInSection('advanced'), hasLength(5));
    expect(schema.group('admin')?.fields, hasLength(2));
    expect(schema.group('appearance')?.fields, hasLength(11));
    expect(
      schema.groups.expand((group) => group.fields).length,
      json['coverage']['fieldTotal'],
    );
    final paths = schema.groups
        .expand((group) => group.fields)
        .map((field) => field.path)
        .toList();
    expect(paths.toSet(), hasLength(paths.length));
    expect(
      schema.groups
          .expand((group) => group.fields)
          .where((field) => field.path.contains('.'))
          .every((field) => field.path.trim().isNotEmpty),
      isTrue,
    );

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
}
