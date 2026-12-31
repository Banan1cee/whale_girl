import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/data/theme/theme_features.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/pages/plugins_page.dart';
import 'package:whale_launcher/ui/pages/themes_page.dart';

import 'support/theme_zip.dart';
import 'support/themed.dart';

class _TestMarket extends PluginMarketService {
  _TestMarket({required super.rootDirectory});
  late final bundle = validatePackage(themeZip('1.0.0', name: 'Field Notes'));
  @override
  Future<List<InstalledPlugin>> listInstalled() async => [
        InstalledPlugin(
            manifest: bundle.manifest,
            bundle: bundle,
            enabled: false,
            installDirectory: rootDirectory)
      ];
  @override
  Future<List<LegacyInstalledPlugin>> listLegacyInstalled() async => [];
  final entries = <PluginCatalogEntry>[];

  @override
  Future<List<PluginCatalogEntry>> catalog({bool force = false}) async =>
      entries;
  @override
  Future<List<PersonaCatalogEntry>> personaCatalog(
          {bool force = false}) async =>
      [];
  @override
  Future<List<PersonaCatalogEntry>> installedPersonas() async => [];
  @override
  Future<Map<String, MarketFavorite>> favorites(Iterable<String> ids) async =>
      {};
  @override
  Future<Map<int, int>> feedback() async => {};
}

class _Controller extends LauncherAppController {
  _Controller(
      {required super.platform,
      required super.pluginMarket,
      super.api,
      super.initialVersion});

  final applied = <String>[];
  @override
  Future<void> applyThemePackage(String pluginId, List<int> bytes,
      {String? installDirectory, String? packageSha256}) async {
    expect(bytes, isNotEmpty);
    expect(installDirectory, pluginMarket.rootDirectory);
    applied.add(packageSha256!);
  }

  @override
  Future<bool> disclaimerAcknowledged() async => true;
}

void main() {
  testWidgets('market manages files and delegates switching to Appearance',
      (tester) async {
    tester.view.physicalSize = const Size(1160, 940);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final root = Directory.systemTemp.createTempSync('theme-files-');
    addTearDown(() => root.deleteSync(recursive: true));
    final market = _TestMarket(rootDirectory: root.path);
    bool marketEnabled = true;
    final host = _Controller(
      platform: LauncherPlatform(root.path),
      pluginMarket: market,
      initialVersion: '4.10.0',
      api: LauncherApi(
          client: MockClient((_) async => http.Response(
              '{"ok":true,"features":[{"key":"plugins","value":$marketEnabled}]}',
              200))),
    );
    addTearDown(host.dispose);
    host.selectPage(LauncherPage.themes);
    await tester.pumpWidget(themed(ThemesPage(controller: host)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('获取主题'));
    await tester.pumpAndSettle();
    expect(host.page, LauncherPage.plugins);
    await tester.pumpWidget(themed(PluginsPage(controller: host)));
    await tester.pumpAndSettle();
    expect(find.text('下载、更新和卸载主题文件。'), findsOneWidget);
    await tester.tap(find.text('已安装').first);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('installed-rollback-theme')));
    await tester.pumpAndSettle();
    expect(find.text('启用'), findsNothing);
    expect(find.text('停用'), findsNothing);
    expect(find.text('恢复上一版'), findsOneWidget);
    expect(find.text('卸载'), findsOneWidget);
    expect(ThemeFeature.byId['plugins.themes']!.actions,
        isNot(contains('toggleItem')));
    expect(ThemeFeature.byId['plugins.themes']!.actions,
        isNot(contains('toggle')));
    expect(ThemeFeature.byId['themes.installed']!.actions,
        containsAll(['apply', 'restore']));
    await tester.tap(find.text('前往外观与主题'));
    await tester.pumpAndSettle();
    expect(host.page, LauncherPage.themes);
    expect(host.activeTheme, isNull);
    await tester.pumpWidget(themed(ThemesPage(controller: host)));
    await tester.pumpAndSettle();
    expect(find.text('Field Notes'), findsWidgets);
    await tester.tap(find.text('应用主题'));
    await tester.pumpAndSettle();
    expect(find.text('应用可执行主题'), findsNothing);
    expect(host.applied, [market.bundle.packageSha256]);
    marketEnabled = false;
    await tester.tap(find.text('应用主题'));
    await tester.pumpAndSettle();
    expect(find.textContaining('插件总开关'), findsWidgets);
    expect(find.text('允许并应用'), findsNothing);
    expect(host.applied, [market.bundle.packageSha256]);
    expect(host.activeTheme, isNull);
  });
}
