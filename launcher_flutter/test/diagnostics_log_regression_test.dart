import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/pages/diagnostics_page.dart';
import 'package:whale_launcher/ui/pages/bridge_page.dart';

class _LowIntegrityPlatform extends LauncherPlatform {
  _LowIntegrityPlatform() : super(Directory.systemTemp.path);
  @override
  bool get isWindows => true;

  @override
  Future<Map<String, String>> readProcessIntegrity(int kernelPid) async =>
      {'launcher': 'low', 'kernel': 'unknown'};
}

Widget themed(Widget child) => LauncherTheme(
    colors: LauncherColors.dark(),
    config: const LauncherUiConfig(),
    child: MaterialApp(home: Scaffold(body: child)));

void main() {
  for (final isBridge in [true, false]) {
    testWidgets(
        'structured log levels override stderr on ${isBridge ? "bridge" : "diagnostics"}',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1380, 3000);
      final c = LauncherAppController(
          platform: LauncherPlatform(Directory.systemTemp.path));
      addTearDown(c.dispose);
      c.logs.addAll([
        '12:00:01  E  \x1b[32m2026-12-24 12:00:01 [wechatauto] [INFO] [guia.py:1] 无异常\x1b[0m',
        '12:00:02  B  2026-12-24 12:00:02 [wechatauto] [CRITICAL] [test.py:2] critical fixture',
        '12:00:03  E  Traceback (most recent call last):',
        '12:00:04  E  2026-12-24 12:00:04 [wechatauto] [ERROR] [test.py:4] text [INFO]',
        '12:00:05  E  2026-12-24 12:00:05 [wechatauto] [WARNING] [test.py:5] keep warning',
      ]);
      await tester.pumpWidget(themed(isBridge
          ? BridgePage(controller: c)
          : DiagnosticsPage(controller: c)));
      await tester.pump(const Duration(milliseconds: 300));
      if (isBridge) expect(find.textContaining('错误 3 条'), findsOneWidget);
      final filter = find.text(isBridge ? '仅错误' : '仅异常');
      await tester.ensureVisible(filter);
      await tester.tap(filter);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('无异常'), findsNothing);
      expect(find.textContaining('keep warning'), findsNothing);
      expect(find.textContaining('critical fixture'), findsOneWidget);
      expect(find.textContaining('Traceback'), findsOneWidget);
      expect(find.textContaining('text [INFO]'), findsOneWidget);
    });
  }

  testWidgets('低完整性和普通非管理员分开提示，不自动改系统权限', (tester) async {
    final c = LauncherAppController(platform: _LowIntegrityPlatform());
    addTearDown(c.dispose);
    await tester.pumpWidget(themed(DiagnosticsPage(controller: c)));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('低完整性'), findsOneWidget);
    expect(find.textContaining('可能无法保存'), findsOneWidget);
    expect(find.textContaining('自动提权'), findsNothing);
  });
}
