import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/theme/theme_startup_guard.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/main.dart' as app;
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/widgets/theme_feature_layer.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('switch between native and bundled UI without a plugin install',
      (tester) async {
    final root = await Directory.systemTemp.createTemp('builtin-switch-');
    final platform = LauncherPlatform(root.path, environment: {
      'FLUTTER_TEST': 'true',
      'WHALE_DATA_HOME': '${root.path}/data',
      'WHALE_CONFIG_HOME': '${root.path}/config',
    });
    final guard = ThemeStartupGuard(platform.dataDirectory);
    final store = LauncherThemeStore(platform.dataDirectory);
    final c = LauncherAppController(
        platform: platform, themeStartupGuard: guard, initialVersion: '4.10.0');
    Future<void> waitFor(bool Function() ready, String reason) async {
      for (var i = 0; i < 450 && !ready(); i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(ready(), isTrue, reason: '$reason · ${c.statusText}');
    }

    try {
      c.selectPage(LauncherPage.themes);
      await tester.pumpWidget(app.LauncherApp(controller: c));
      final choice = find.byKey(const ValueKey('theme:bundled_whalehaus'));
      await waitFor(() => choice.evaluate().isNotEmpty, '内置主题未出现');
      expect(find.text('鲸鲸原生外观'), findsOneWidget);
      expect(find.text('正在使用'), findsOneWidget);
      await tester.ensureVisible(choice);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(choice);
      await waitFor(() => c.activeTheme?.isBundled == true, '内置主题未就绪');
      expect(c.activeThemePluginId, isEmpty);
      expect(c.activeTheme?.id, 'whalehaus');
      expect(c.page, LauncherPage.status);
      expect(guard.needsRecovery, isFalse);
      expect(store.loadSelection()?.package.isBundled, isTrue);
      expect(await c.pluginMarket.listInstalled(), isEmpty);
      expect(find.byType(ThemeFeatureLayer), findsOneWidget);
      final bar = find.byKey(const ValueKey('launcher-top-bar'));
      await waitFor(
          () =>
              bar.evaluate().isNotEmpty &&
              tester.widget<Container>(bar).constraints?.maxHeight == null,
          '原生工具栏未接入完整主题');
      final power = find.descendant(of: bar, matching: find.byTooltip('启动'));
      expect(power.hitTestable(), findsOneWidget);
      expect(tester.getRect(bar).right,
          greaterThanOrEqualTo(tester.getRect(power).right));
      await tester.tap(find.byTooltip('查看内核、桥接与微信状态'));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('恢复与管理主题'));
      await tester.pump(const Duration(milliseconds: 450));
      expect(c.page, LauncherPage.themes);
      await waitFor(() => find.text('恢复内置').evaluate().isNotEmpty, '找不到原生外观');
      await tester.tap(find.text('恢复内置'));
      await waitFor(() => c.activeTheme == null, '未能切回原生界面');
      await tester.pump(const Duration(milliseconds: 350));
      expect(c.activeExecutableTheme, isNull);
      expect(store.loadSelection(), isNull);
      expect(guard.needsRecovery, isFalse);
      expect(find.text('自定义内置外观'), findsOneWidget);
      expect(find.byType(ThemeFeatureLayer), findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      c.dispose();
      await root.delete(recursive: true);
    }
  }, skip: !Platform.isWindows);
}
