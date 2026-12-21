import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/data/theme/launcher_executable_theme.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';

void main() {
  for (final name in [
    'html-full-theme',
    'html-light-theme',
    'html-minimal-theme',
    'html-partial-theme',
    'color-theme'
  ]) {
    test('$name developer ZIP installs and reopens without changing assets',
        () async {
      final directory =
          await Directory.systemTemp.createTemp('theme-official-');
      final service = PluginMarketService(rootDirectory: directory.path);
      PluginMarketService? reopened;
      try {
        final source = Directory('examples/$name').absolute;
        final output = File('${directory.path}/theme.zip');
        final command = await Process.run('node', [
          '../scripts/theme-dev.js',
          'pack',
          source.path,
          output.path,
        ]);
        expect(command.exitCode, 0,
            reason: '${command.stdout}\n${command.stderr}');
        final bundle = service.validatePackage(await output.readAsBytes());
        final manifest =
            jsonDecode(await File('${source.path}/plugin.json').readAsString())
                as Map;
        expect(bundle.manifest.id, manifest['id']);
        expect(bundle.manifest.isExecutableTheme, isTrue);
        await service.install(bundle);
        reopened = PluginMarketService(rootDirectory: directory.path);
        final installed = (await reopened.listInstalled()).single;
        expect(installed.id, bundle.manifest.id);
        for (final entry in bundle.files.entries) {
          expect(
            await File('${installed.installDirectory}/${entry.key}')
                .readAsBytes(),
            entry.value,
            reason: '${entry.key} survives installation and reopen',
          );
        }
        if (name != 'color-theme') {
          final executable = LauncherExecutableTheme.parse(
            package: LauncherThemePackage.parse(installed.bundle.entryBytes,
                allowExecutable: true),
            installDirectory: installed.installDirectory,
            archiveFiles: {
              'plugin.json',
              installed.manifest.entry,
              ...installed.bundle.files.keys,
            },
            checkFiles: true,
          );
          if (name == 'html-partial-theme') {
            expect(executable.surfaceFor('status')?.entry, 'ui/status.html');
            expect(
                executable.surfaceFor('settings')?.entry, 'ui/settings.html');
            expect(executable.surfaceFor('persona'), isNull);
          } else {
            expect(executable.fullSurface?.entry, 'ui/index.html');
            expect(executable.fullSurface?.script, 'ui/app.js');
          }
        }
        await reopened.uninstall(installed.id);
        expect(await reopened.listInstalled(), isEmpty);
      } finally {
        reopened?.close();
        service.close();
        await directory.delete(recursive: true);
      }
    });
  }
}
