import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';

void main() {
  late Directory directory;
  late PluginMarketService service;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'whale-plugin-service-',
    );
    service = PluginMarketService(rootDirectory: directory.path);
  });

  tearDown(() async {
    service.close();
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  test('validates and installs a whitelisted plugin package', () async {
    final bytes = _pluginZip();
    final bundle = service.validatePackage(bytes);

    expect(bundle.manifest.id, 'test-tool');
    expect(bundle.manifest.level, 1);
    expect(bundle.manifest.entry, 'plugin.wasm');

    await service.install(bundle);
    var installed = await service.listInstalled();
    expect(installed, hasLength(1));
    expect(installed.single.enabled, isFalse);

    await service.enable('test-tool');
    installed = await service.listInstalled();
    expect(installed.single.enabled, isTrue);

    await service.saveSettings('test-tool', <String, dynamic>{'value': 3});
    expect(await service.readSettings('test-tool'), <String, dynamic>{
      'value': 3,
    });

    await service.disable('test-tool');
    installed = await service.listInstalled();
    expect(installed.single.enabled, isFalse);

    await service.uninstall('test-tool');
    expect(await service.listInstalled(), isEmpty);
  });

  test('rejects archive path traversal', () {
    final archive = Archive()
      ..addFile(ArchiveFile.string('plugin.json', _manifestJson()))
      ..addFile(ArchiveFile.bytes('plugin.wasm', <int>[0, 97, 115, 109]))
      ..addFile(ArchiveFile.string('../outside.txt', 'bad'));
    final bytes = ZipEncoder().encodeBytes(archive);

    expect(
      () => service.validatePackage(Uint8List.fromList(bytes)),
      throwsA(isA<PluginMarketException>()),
    );
  });

  test('rejects symbolic links in packages', () {
    final archive = Archive()
      ..addFile(ArchiveFile.string('plugin.json', _manifestJson()))
      ..addFile(ArchiveFile.bytes('plugin.wasm', <int>[0, 97, 115, 109]))
      ..addFile(ArchiveFile.symlink('link.wasm', 'plugin.wasm'));
    final bytes = ZipEncoder().encodeBytes(archive);

    expect(
      () => service.validatePackage(Uint8List.fromList(bytes)),
      throwsA(isA<PluginMarketException>()),
    );
  });

  test('parses market catalog and ignores malformed entries', () {
    final manifest = jsonDecode(_manifestJson()) as Map<String, dynamic>;
    final catalog = jsonEncode(<Object>[
      <String, dynamic>{
        'manifest': manifest,
        'manifestSha256': '1' * 64,
        'package': <String, dynamic>{
          'path': 'packages/test-tool-1.0.0.zip',
          'download':
              'https://raw.githubusercontent.com/example/repo/main/packages/test-tool-1.0.0.zip',
          'sha256': '2' * 64,
          'bytes': 1024,
        },
        'display': <String, dynamic>{
          'updatedAt': '2026-12-10T10:00:00+08:00',
        },
      },
      <String, dynamic>{'manifest': <String, dynamic>{}},
    ]);

    final entries = service.parseCatalog(
      Uint8List.fromList(utf8.encode(catalog)),
    );
    expect(entries, hasLength(1));
    expect(entries.single.id, 'test-tool');
    expect(entries.single.packageBytes, 1024);
  });

  test('validates level-0 theme id against plugin manifest', () {
    final valid = service.validatePackage(_themeZip());
    expect(valid.manifest.level, 0);
    expect(valid.manifest.id, 'test-theme');

    final mismatch = _themeZip(themeId: 'other-theme');
    expect(
      () => service.validatePackage(mismatch),
      throwsA(isA<PluginMarketException>()),
    );
  });

  test(
      'legacy level-0 theme applies, restores after restart, disables and uninstalls',
      () async {
    final bundle = service.validatePackage(_themeZip());
    final installed = await service.install(bundle);
    final theme = LauncherThemePackage.parse(bundle.entryBytes);
    final store = LauncherThemeStore(
      '${directory.path}/data',
    );
    await store.save(theme, pluginId: bundle.manifest.id);
    final reopenedStore = LauncherThemeStore('${directory.path}/data');
    expect(reopenedStore.loadSelection()?.pluginId, bundle.manifest.id);
    expect(
      reopenedStore.loadSelection()?.package.visualDigest(),
      theme.visualDigest(),
    );
    await service.disable(installed.id);
    await service.uninstall(installed.id);
    expect(
      Directory(installed.installDirectory).existsSync(),
      isTrue,
      reason: 'theme data is retained while only executable assets are removed',
    );
    expect(await service.listInstalled(), isEmpty);
    await store.clear();
    expect(
        LauncherThemeStore('${directory.path}/data').loadSelection(), isNull);
  });

  test('executable theme installs assets and survives restart lifecycle',
      () async {
    final bundle = service.validatePackage(_executableThemeZip());
    expect(bundle.manifest.level, 1);
    expect(bundle.manifest.isExecutableTheme, isTrue);
    expect(
        bundle.files.keys,
        containsAll(<String>[
          'ui/dashboard.json',
          'ui/dashboard.html',
          'ui/dashboard.js',
          'background/backdrop.png',
        ]));

    await service.install(bundle);
    final reopened = PluginMarketService(rootDirectory: directory.path);
    try {
      final listed = await reopened.listInstalled();
      expect(listed, isNotEmpty);
      final installed = listed.single;
      expect(installed.manifest.isExecutableTheme, isTrue);
      expect(
        File('${installed.installDirectory}/ui/dashboard.json').existsSync(),
        isTrue,
      );
      expect(
        File('${installed.installDirectory}/background/backdrop.png')
            .existsSync(),
        isTrue,
      );
      await reopened.enable(installed.id);
      expect((await reopened.listInstalled()).single.enabled, isFalse,
          reason: 'themes are activated through the theme store, not grants');
      await reopened.disable(installed.id);
      await reopened.uninstall(installed.id);
      expect(await reopened.listInstalled(), isEmpty);
      expect(
        File('${installed.installDirectory}/ui/dashboard.json').existsSync(),
        isFalse,
      );
    } finally {
      reopened.close();
    }
  });

  test('executable theme rejects undeclared archive files', () {
    final archive = Archive()
      ..addFile(
        ArchiveFile.string('plugin.json', _executableThemeManifestJson()),
      )
      ..addFile(ArchiveFile.string('theme.json', _executableThemeJson()))
      ..addFile(ArchiveFile.string('ui/dashboard.json', _widgetDocument()))
      ..addFile(ArchiveFile.string('ui/dashboard.html', '<html></html>'))
      ..addFile(ArchiveFile.string('ui/dashboard.js', 'document.title="x";'))
      ..addFile(ArchiveFile.bytes('background/backdrop.png', _pngBytes))
      ..addFile(ArchiveFile.string('ui/smuggled.js', 'alert(1)'));
    final bytes = Uint8List.fromList(ZipEncoder().encodeBytes(archive));
    expect(
      () => service.validatePackage(bytes),
      throwsA(isA<PluginMarketException>()),
    );
  });
}

Uint8List _pluginZip() {
  final archive = Archive()
    ..addFile(ArchiveFile.string('plugin.json', _manifestJson()))
    ..addFile(ArchiveFile.bytes('plugin.wasm', <int>[0, 97, 115, 109, 1, 0]));
  return Uint8List.fromList(ZipEncoder().encodeBytes(archive));
}

String _manifestJson() => const JsonEncoder.withIndent('  ').convert(
      <String, dynamic>{
        'format': 'whale-plugin/1',
        'level': 1,
        'id': 'test-tool',
        'name': '测试工具',
        'author': 'Codex',
        'version': '1.0.0',
        'minAppVersion': '4.3.0',
        'description': '测试插件包。',
        'entry': 'plugin.wasm',
        'runtime': 'wasm-restricted',
        'provides': <String, dynamic>{
          'tool.run@1': <String, dynamic>{
            'mode': 'tool',
            'scope': 'manual',
          },
        },
        'calls': <String>[],
      },
    );

Uint8List _themeZip({String themeId = 'test-theme'}) {
  final archive = Archive()
    ..addFile(ArchiveFile.string('plugin.json', _themeManifestJson()))
    ..addFile(
      ArchiveFile.string(
        'theme.json',
        jsonEncode(<String, dynamic>{
          'schema': 1,
          'id': themeId,
          'name': '测试主题',
          'colors': <String, dynamic>{
            'accent': '#86ADFF',
            'background': '#080C12',
            'surface': '#0F151E',
            'text': '#F4F7FA',
          },
          'metrics': <String, dynamic>{'corner': 14},
        }),
      ),
    );
  return Uint8List.fromList(ZipEncoder().encodeBytes(archive));
}

String _themeManifestJson() => jsonEncode(<String, dynamic>{
      'format': 'whale-plugin/1',
      'level': 0,
      'id': 'test-theme',
      'name': '测试主题',
      'author': 'Codex',
      'version': '1.0.0',
      'minAppVersion': '4.3.0',
      'description': '测试主题。',
      'entry': 'theme.json',
      'runtime': 'theme-data',
      'provides': <String, dynamic>{},
      'calls': <String>[],
    });

Uint8List _executableThemeZip() {
  final archive = Archive()
    ..addFile(
      ArchiveFile.string('plugin.json', _executableThemeManifestJson()),
    )
    ..addFile(ArchiveFile.string('theme.json', _executableThemeJson()))
    ..addFile(ArchiveFile.string('ui/dashboard.json', _widgetDocument()))
    ..addFile(ArchiveFile.string('ui/dashboard.html', '<html></html>'))
    ..addFile(ArchiveFile.string('ui/dashboard.js', 'document.title="x";'))
    ..addFile(ArchiveFile.bytes('background/backdrop.png', _pngBytes));
  return Uint8List.fromList(ZipEncoder().encodeBytes(archive));
}

String _executableThemeManifestJson() => jsonEncode(<String, dynamic>{
      'format': 'whale-plugin/1',
      'level': 1,
      'id': 'test-exec-theme',
      'name': '测试可执行主题',
      'author': 'Codex',
      'version': '1.0.0',
      'minAppVersion': '4.3.0',
      'description': '测试可执行主题。',
      'entry': 'theme.json',
      'runtime': 'theme-runtime',
      'provides': <String, dynamic>{},
      'calls': <String>[],
    });

String _executableThemeJson() => jsonEncode(<String, dynamic>{
      'schema': 1,
      'id': 'test-exec-theme',
      'name': '测试可执行主题',
      'colors': <String, dynamic>{
        'accent': '#86ADFF',
        'background': '#080C12',
        'surface': '#0F151E',
        'text': '#F4F7FA',
      },
      'background': <String, dynamic>{
        'image': 'background/backdrop.png',
        'fit': 'cover',
        'blur': 8,
        'opacity': 0.9,
      },
      'ui': <String, dynamic>{
        'surfaces': <Object>[
          <String, dynamic>{
            'pages': <String>['status', 'settings'],
            'engine': 'widget',
            'entry': 'ui/dashboard.json',
            'mode': 'replace',
          },
          <String, dynamic>{
            'page': 'diagnostics',
            'engine': 'html',
            'entry': 'ui/dashboard.html',
            'script': 'ui/dashboard.js',
            'mode': 'replace',
          },
        ],
      },
    });

String _widgetDocument() => jsonEncode(<String, dynamic>{
      'type': 'column',
      'children': <Object>[
        <String, dynamic>{'type': 'text', 'text': 'Custom theme'},
        <String, dynamic>{
          'type': 'button',
          'text': 'Settings',
          'page': 'settings',
        },
      ],
    });

final Uint8List _pngBytes = Uint8List.fromList(base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Wl2nQAAAABJRU5ErkJggg==',
));
