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

const _sha256 =
    '6f562664af3bfe9d2a46bd833171c80c2558300de07f7d6ef130498cb401b4b4';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const directory = String.fromEnvironment('THEME_DIR');

  testWidgets(
      'Whalehaus 2.0.2 opens the unmodified ZIP with an embedded toolbar',
      (tester) async {
    final root = await Directory.systemTemp.createTemp('whalehaus-');
    final platform = LauncherPlatform(root.path, environment: {
      'FLUTTER_TEST': 'true',
      'WHALE_DATA_HOME': '${root.path}/data',
      'WHALE_CONFIG_HOME': '${root.path}/config',
    });
    final guard = ThemeStartupGuard(platform.dataDirectory);
    final c = LauncherAppController(
        platform: platform, themeStartupGuard: guard, initialVersion: '4.10.0');
    try {
      final market = c.pluginMarket;
      final file = File('$directory/whalehaus-2.0.2.zip');
      final bundle = await market.validatePackageAsync(await file.readAsBytes(),
          hostVersion: c.version, expectedSha256: _sha256);
      final installed = await market.install(bundle, hostVersion: c.version);
      c.selectPage(LauncherPage.themes);
      await tester.pumpWidget(app.LauncherApp(controller: c));
      final clock = Stopwatch()..start();
      Object? failure;
      final applied = c
          .applyThemePackage(installed.id, bundle.entryBytes,
              packageSha256: bundle.packageSha256)
          .catchError((Object error) {
        failure = error;
      });
      while (c.activeTheme == null &&
          failure == null &&
          clock.elapsed.inSeconds < 30) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(failure, isNull, reason: c.statusText);
      expect(c.activeThemePluginId, 'whalehaus', reason: c.statusText);
      await applied;
      final readyMs = clock.elapsedMilliseconds;
      expect(guard.needsRecovery, isFalse);
      expect(c.activeExecutableTheme?.packageSha256, _sha256);
      expect(
          LauncherThemeStore(platform.dataDirectory)
              .loadSelection()
              ?.package
              .version,
          '2.0.2');
      expect(find.byType(ThemeFeatureLayer), findsOneWidget);
      final bar = find.byKey(const ValueKey('launcher-top-bar'));
      // 主题先握手，再加载完整功能目录、读取外观偏好并挂载原生工具栏。
      bool attached() =>
          bar.evaluate().isNotEmpty &&
          tester.widget<Container>(bar).constraints?.maxHeight == null;
      for (var i = 0; i < 160 && !attached(); i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(attached(), isTrue,
          reason: 'The host toolbar did not attach to Whalehaus.');
      debugPrint(
          'Whalehaus ready=${readyMs}ms toolbar=${clock.elapsedMilliseconds}ms');
      await tester.tap(find.byTooltip('查看内核、桥接与微信状态'));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('恢复与管理主题'), findsOneWidget);
      await tester.tap(find.text('恢复与管理主题'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(c.page, LauncherPage.themes);
      expect(find.text('恢复内置'), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      c.dispose();
      await root.delete(recursive: true);
    }
  }, skip: !Platform.isWindows || directory.isEmpty);
}
