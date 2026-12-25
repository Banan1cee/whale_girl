import 'dart:convert';
import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/pages/settings_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

void main() {
  testWidgets('dialogue slider, presets and exact input share one saved value',
      (tester) async {
    tester.view.physicalSize = const Size(1240, 960);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final writes = <int>[];
    final api = LauncherApi(client: MockClient((request) async {
      if (request.method == 'POST') {
        expect(request.url.path, '/api/config');
        final patch = jsonDecode(request.body)['patch'] as Map;
        writes.add(patch['memory.dialogueBudget'] as int);
      }
      return http.Response(
          jsonEncode({
            'ok': true,
            'config': {
              'memory': {'dialogueBudget': 20000},
              'server': {'port': 8787, 'host': '127.0.0.1'},
              'env': {'timezone': ''},
              'log': {'level': 'info'},
              'storage': {'mediaKeepDays': 180, 'mediaMaxMB': 20000}
            },
            'provider': 'deepseek',
            'providers': {
              'deepseek': {
                'models': ['demo']
              }
            },
            'model': 'demo',
          }),
          200);
    }));
    final controller = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path), api: api);
    addTearDown(controller.dispose);
    await tester.pumpWidget(LauncherTheme(
        colors: LauncherColors.dark(),
        config: const LauncherUiConfig(),
        child: MaterialApp(
            home: Scaffold(body: SettingsPage(controller: controller)))));
    for (var i = 0; i < 10 && find.text('高级').evaluate().isEmpty; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    Future<void> tap(String text) async {
      final target = find.text(text).last;
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await tap('高级');
    final row = find.ancestor(
        of: find.text('对话预算(token)'), matching: find.byType(FieldRow));
    final slider = find.descendant(of: row, matching: find.byType(Slider));
    final field = find.descendant(of: row, matching: find.byType(TextField));
    Slider bar() => tester.widget<Slider>(slider);
    String number() => tester.widget<TextField>(field).controller!.text;
    expect(slider, findsOneWidget);
    expect([bar().min, bar().max, bar().divisions, bar().value],
        [2000, 20000, 180, 20000]);
    expect(number(), '20000');
    expect(writes, isEmpty);
    await tap('默认 5,500');
    expect(number(), '5500');
    expect(bar().value, 5500);
    await tester.pump(const Duration(milliseconds: 350));
    expect(writes, [5500]);
    await tester.ensureVisible(slider);
    await tester.tap(slider);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(number(), '11000');
    expect(writes.last, 11000);
    for (final n in [1000, 23456]) {
      await tester.enterText(field, '$n');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(number(), '$n');
      expect(bar().value, n.clamp(2000, 20000));
      expect(writes.last, n);
    }
    final count = writes.length;
    for (final invalid in ['999', '2000.5', '']) {
      await tester.enterText(field, invalid);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(writes, hasLength(count));
    }
    await tap('重度 20,000');
    await tester.pump(const Duration(milliseconds: 350));
    expect(number(), '20000');
    expect(writes.last, 20000);
    tester.view.physicalSize = const Size(390, 800);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('极简 2,000'), findsOneWidget);
    expect(find.text('标准 10,000'), findsOneWidget);
  });
}
