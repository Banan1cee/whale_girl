import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const directory = String.fromEnvironment('THEME_DIR');

  testWidgets('HTML modules, fragments and live plugin notifications',
      (tester) async {
    final root = await Directory.systemTemp.createTemp('whale-module-');
    final c = LauncherAppController(
        initialVersion: '4.10.0',
        platform: LauncherPlatform(root.path, environment: {
          'FLUTTER_TEST': 'true',
          'WHALE_DATA_HOME': '${root.path}/data',
          'WHALE_CONFIG_HOME': '${root.path}/config'
        }));
    try {
      final market = c.pluginMarket;
      await market.watchInstallations();
      final zip = ZipDecoder().decodeBytes(
          await File('$directory/html-full-theme.zip').readAsBytes());
      final plugin =
          jsonDecode(utf8.decode(zip.findFile('plugin.json')!.content));
      final theme =
          jsonDecode(utf8.decode(zip.findFile('theme.json')!.content));
      plugin['minAppVersion'] = '4.10.0';
      if (Platform.isWindows) theme['ui']['engine'] = 'webview2';
      const extra = {
        'ui/lib/main.mjs': 'export {value} from "./child.mjs";',
        'ui/lib/child.mjs': 'export const value="鲸鲸";',
        'ui/config.json': '{"title":"鲸鲸"}',
        'ui/part.html': '<span>鲸鲸</span>',
        'ui/title.txt': '鲸鲸',
      };
      theme['ui']['assets'].addAll(extra.keys);
      for (final entry in extra.entries) {
        zip.addFile(ArchiveFile.string(entry.key, entry.value));
      }
      zip
        ..addFile(ArchiveFile.string('plugin.json', jsonEncode(plugin)))
        ..addFile(ArchiveFile.string('theme.json', jsonEncode(theme)))
        ..addFile(ArchiveFile.string('ui/app.js', r"""
          (async () => {
            const {value} = await import(new URL('lib/main.mjs', document.baseURI).href);
            const config = await whale.assets.readJson('ui/config.json');
            const part = await whale.assets.readText('ui/part.html');
            const title = await whale.assets.readText('ui/title.txt');
            if (config.title !== value || title !== value || part !== '<span>'+value+'</span>') return;
            whale.events.on('plugins.changed', async ({revision}) => {
              const list = await whale.plugins.list();
              const active = list.some(item => item.id === 'html-full-example' && item.enabled);
              if (active) await whale.storage.set('inventory', revision + ':' + list.length);
            });
            await whale.theme.ready();
          })();
        """));
      final item = await market.install(
          await market.validatePackageAsync(ZipEncoder().encodeBytes(zip)));
      final storage = c.storageForTheme(item.id);
      await tester.pumpWidget(app.LauncherApp(controller: c));
      Future<void> expectInventory(String expected) async {
        for (var i = 0; i < 200; i++) {
          await tester.pump(const Duration(milliseconds: 50));
          if (await storage.get('inventory') == expected) return;
        }
        expect(await storage.get('inventory'), expected, reason: c.statusText);
      }

      Object? failure;
      final applied = c
          .applyThemePackage(item.id, item.bundle.entryBytes,
              packageSha256: item.bundle.packageSha256)
          .catchError((Object error) {
        failure = error;
      });
      await expectInventory('1:1');
      await applied;
      expect(failure, isNull);
      final added = await market.install(await market.validatePackageAsync(
          await File('$directory/html-minimal-theme.zip').readAsBytes()));
      await expectInventory('2:2');
      await market.uninstall(added.id);
      await expectInventory('3:1');
      expect(c.isCurrentTheme(item), isTrue);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      c.dispose();
      await root.delete(recursive: true);
    }
  },
      skip: directory.isEmpty ||
          !(Platform.isWindows || Platform.isLinux || Platform.isMacOS));
}
