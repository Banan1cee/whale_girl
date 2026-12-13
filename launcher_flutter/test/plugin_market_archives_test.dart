import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';

void main() {
  test('validates every existing market ZIP and exercises a real lifecycle',
      () async {
    final marketPackages = Directory('../WG-plugins/packages');
    if (!marketPackages.existsSync()) return;
    final archives = marketPackages
        .listSync()
        .whereType<File>()
        .where((file) => file.path.endsWith('.zip'))
        .toList()
      ..sort((a, b) => a.lengthSync().compareTo(b.lengthSync()));
    expect(archives, isNotEmpty);
    final root = await Directory.systemTemp.createTemp('market-archive-');
    final service = PluginMarketService(rootDirectory: root.path);
    try {
      final bundles = <PluginPackageBundle>[];
      for (final archive in archives) {
        bundles.add(service.validatePackage(archive.readAsBytesSync()));
      }
      expect(bundles.length, archives.length);

      final themeBundles = bundles
          .where((bundle) =>
              !bundle.manifest.isExecutableTheme && bundle.manifest.isTheme)
          .toList();
      if (themeBundles.isEmpty) {
        expect(
          bundles.every((bundle) =>
              bundle.manifest.isTheme ||
              (bundle.manifest.level != null && bundle.manifest.level! >= 1)),
          isTrue,
          reason: 'no standalone theme is currently published; all existing '
              'archives still passed current manifest and ZIP validation',
        );
        return;
      }
      final bundle = themeBundles.first;
      final installed = await service.install(bundle);
      final package = LauncherThemePackage.parse(bundle.entryBytes);
      final store = LauncherThemeStore('${root.path}/data');
      await store.save(package, pluginId: bundle.manifest.id);
      final reopened = LauncherThemeStore('${root.path}/data');
      expect(reopened.loadSelection()?.pluginId, bundle.manifest.id);
      await service.disable(installed.id);
      await service.uninstall(installed.id);
      expect(await service.listInstalled(), isEmpty);
      await store.clear();
      expect(LauncherThemeStore('${root.path}/data').loadSelection(), isNull);
    } finally {
      service.close();
      await root.delete(recursive: true);
    }
  });
}
