import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/main.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/shell/launcher_shell.dart';

LauncherThemePackage _package(String accent) =>
    LauncherThemePackage.parse(utf8.encode(jsonEncode({
      'schema': 1,
      'id': 'motion-test',
      'name': 'Motion',
      'colors': {'accent': accent},
    })));

void main() {
  testWidgets('A page notification must not animate an unchanged package theme',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final root = Directory.systemTemp.createTempSync('launcher-motion-');
    addTearDown(() => root.deleteSync(recursive: true));
    Directory('${root.path}/data').createSync();
    final controller = LauncherAppController(
      platform: LauncherPlatform(root.path,
          environment: const {'FLUTTER_TEST': 'true'}),
      api: LauncherApi(
        client: MockClient((_) async => http.Response('{"ok":false}', 200)),
        localRead: (_) async => {'ok': false},
      ),
    )..activeTheme = _package('#2658FF');
    addTearDown(controller.dispose);
    await tester.pumpWidget(LauncherApp(controller: controller));
    await tester.pumpAndSettle();
    ThemeData theme() =>
        tester.widget<MaterialApp>(find.byType(MaterialApp)).theme!;
    LauncherTheme palette() => tester.widget<LauncherTheme>(find.ancestor(
        of: find.byType(MaterialApp), matching: find.byType(LauncherTheme)));
    final original = theme();
    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    final shell = tester.widget<LauncherShell>(find.byType(LauncherShell));
    final tokens = palette().tokens;
    final colors = palette().colors;
    controller.setCompact(!controller.compactSidebar);
    await tester.pump();
    expect(theme(), same(original));
    expect(tester.widget<MaterialApp>(find.byType(MaterialApp)), same(app));
    expect(
        tester.widget<LauncherShell>(find.byType(LauncherShell)), same(shell));
    expect(palette().tokens, same(tokens));
    expect(palette().colors, same(colors));
    controller.activeTheme = _package('#DD542B');
    controller.setCompact(!controller.compactSidebar);
    await tester.pumpAndSettle();
    expect(theme(), isNot(same(original)));
    expect(palette().colors.accent, const Color(0xffdd542b));
    controller.activeTheme = null;
    controller.setCompact(!controller.compactSidebar);
    await tester.pumpAndSettle();
    expect(palette().colors.accent, isNot(const Color(0xffdd542b)));
    final builtIn = theme();
    final beforeLog = tester.widget<LauncherShell>(find.byType(LauncherShell));
    controller.appendUiLog('I', 'shell refresh probe');
    // 写入单条日志不会主动发通知，切换暂停状态才会触发实际监听器。
    controller.setLogPaused(true);
    await tester.pump();
    expect(tester.widget<LauncherShell>(find.byType(LauncherShell)),
        same(beforeLog));
    controller.selectPage(LauncherPage.diagnostics);
    await tester.pump();
    expect(tester.widget<LauncherShell>(find.byType(LauncherShell)),
        isNot(same(beforeLog)));
    expect(theme(), same(builtIn));
    expect(controller.page, LauncherPage.diagnostics);
    final diagnostics =
        tester.widget<LauncherShell>(find.byType(LauncherShell));
    controller.appendUiLog('I', 'visible log update');
    controller.setLogPaused(false);
    await tester.pumpAndSettle();
    expect(find.textContaining('visible log update'), findsOneWidget);
    expect(tester.widget<LauncherShell>(find.byType(LauncherShell)),
        same(diagnostics));
    controller.clearLogs();
    await tester.pump();
    expect(find.textContaining('visible log update'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
