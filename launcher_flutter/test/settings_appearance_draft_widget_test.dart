import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/pages/settings_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';

void main() {
  testWidgets('unsaved appearance draft survives SettingsPage destruction',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final api = LauncherApi(client: MockClient((request) async {
      final response = switch ('${request.method} ${request.url.path}') {
        'GET /api/config' => {
            'ok': true,
            'config': <String, dynamic>{},
            'secrets': <String, dynamic>{},
          },
        'GET /api/settings' => {
            'ok': true,
            'provider': 'deepseek',
            'baseUrl': 'https://api.deepseek.com',
            'model': 'deepseek-flash',
            'providers': {
              'deepseek': {
                'label': 'DeepSeek 官方',
                'baseUrl': 'https://api.deepseek.com',
                'model': 'deepseek-flash',
                'models': ['deepseek-flash'],
                'visionModels': <String>[],
              },
            },
          },
        _ => throw StateError('Unexpected request ${request.url.path}'),
      };
      return http.Response(jsonEncode(response), 200,
          headers: {'content-type': 'application/json'});
    }));
    final controller = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path), api: api);
    addTearDown(controller.dispose);

    Widget page() => LauncherTheme(
          colors: LauncherColors.dark(),
          config: const LauncherUiConfig(),
          child: MaterialApp(
              home: Scaffold(body: SettingsPage(controller: controller))),
        );

    await tester.pumpWidget(page());
    await tester.pump(const Duration(milliseconds: 300));
    final accent = find.byWidgetPredicate((widget) =>
        widget is TextField && widget.decoration?.hintText == '#RRGGBB');
    expect(accent, findsNWidgets(3));
    await tester.ensureVisible(accent.first);
    await tester.enterText(accent.first, '#123456');
    await tester.pump();

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(page());
    await tester.pump(const Duration(milliseconds: 300));

    final reopened = find.byWidgetPredicate((widget) =>
        widget is TextField && widget.decoration?.hintText == '#RRGGBB');
    expect(
        tester.widget<TextField>(reopened.first).controller?.text, '#123456');
    expect(
        controller.themeSettingsDrafts.isDirty('launcher/settings/appearance'),
        isTrue);
    expect(tester.takeException(), isNull);
  });
}
