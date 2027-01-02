import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/data/plugins/plugin_market_category.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/data/theme/launcher_executable_theme.dart';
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

  test('hot plug publishes committed changes in order and keeps plugin data',
      () async {
    final changes = <PluginInstallationChange>[];
    var visible = <InstalledPlugin>[];
    final subscription = service.installationChanges.listen((change) {
      changes.add(change);
      visible = change.applyTo(visible);
    });
    addTearDown(subscription.cancel);
    final bundle = service.validatePackage(_pluginZip());
    final first = await service.install(bundle);
    expect(visible.single.id, first.id);
    await expectLater(
        service.install(bundle), throwsA(isA<PluginMarketException>()));
    expect(changes, hasLength(1));
    final data = File('${first.installDirectory}/data/preserved');
    await data.writeAsString('kept');
    await Future.wait([
      service.enable(first.id),
      service.saveSettings(first.id, {'value': 4})
    ]);
    expect(visible.single.enabled, isTrue);
    await service.disable(first.id);
    expect(visible.single.enabled, isFalse);
    await service.uninstall(first.id);
    expect(visible, isEmpty);
    expect(changes.last.hasResidualData, isTrue);
    expect(changes.map((item) => item.kind), [
      PluginChangeKind.installed,
      PluginChangeKind.enabled,
      PluginChangeKind.settings,
      PluginChangeKind.disabled,
      PluginChangeKind.removed
    ]);
    expect(changes.map((item) => item.revision), [1, 2, 3, 4, 5]);
    expect(await data.readAsString(), 'kept');
    expect(await service.listInstalled(), isEmpty);
  });

  test('permissions confirmed for a previous build never grant the replacement',
      () async {
    final approved =
        await service.install(service.validatePackage(_pluginZip()));
    await service.enable(approved.id);
    final archive = ZipDecoder().decodeBytes(_pluginZip())
      ..addFile(
          ArchiveFile.bytes('plugin.wasm', [0, 97, 115, 109, 1, 0, 0, 0]));
    final update = service.validatePackage(ZipEncoder().encodeBytes(archive));
    await service.install(update, replaceExisting: true);
    await expectLater(
        service.enableForHost(approved.id, '4.10.0',
            const PluginInstallPermissions(), approved.bundle.packageSha256),
        throwsA(isA<PluginMarketException>()));
    expect((await service.listInstalled()).single.enabled, isFalse);
    await service.enableForHost(approved.id, '4.10.0',
        const PluginInstallPermissions(), update.packageSha256);
    final stale = approved.bundle.packageSha256;
    await expectLater(
        service.saveSettings(approved.id, {'old': true}, expectedSha256: stale),
        throwsA(isA<PluginMarketException>()));
    await expectLater(service.disable(approved.id, expectedSha256: stale),
        throwsA(isA<PluginMarketException>()));
    await expectLater(service.uninstall(approved.id, expectedSha256: stale),
        throwsA(isA<PluginMarketException>()));
    expect(await service.readSettings(approved.id), isEmpty);
    expect((await service.listInstalled()).single.enabled, isTrue);
  });

  test('first install reconciles files committed after the ZIP notification',
      () async {
    await service.watchInstallations();
    final bundle = service.validatePackage(_pluginZip());
    final id = bundle.manifest.id;
    final root = service.pluginsRoot;
    final dir = await Directory('$root/$id').create();
    final changes = <PluginInstallationChange>[];
    final sub = service.installationChanges.listen(changes.add);
    addTearDown(sub.cancel);
    await File('$root/$id.zip').writeAsBytes(bundle.archiveBytes);
    // Let the initial debounced read see the incomplete installation.
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(changes, isEmpty);
    for (final entry in {
      'plugin.json': bundle.manifestBytes,
      bundle.manifest.entry: bundle.entryBytes,
      ...bundle.files,
    }.entries) {
      final file = File('${dir.path}/${entry.key}');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(entry.value);
    }
    for (var i = 0; i < 150 && changes.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(changes.single.item?.id, id);
    expect(changes.single.kind, PluginChangeKind.installed);
  });

  test(
      'directory notifications reconcile a second installer without duplicate events',
      () async {
    final other = PluginMarketService(rootDirectory: directory.path);
    addTearDown(other.close);
    await service.watchInstallations();
    await service.watchInstallations();
    expect(service.watchingInstallations, isTrue);
    final changes = <PluginInstallationChange>[];
    final sub = service.installationChanges.listen(changes.add);
    addTearDown(sub.cancel);
    Future<void> expectCount(int count) async {
      for (var i = 0; i < 150 && changes.length < count; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(changes, hasLength(count));
    }

    final bundle = other.validatePackage(_pluginZip());
    final root = service.pluginsRoot;
    await File('$root/orphan.zip').writeAsBytes(bundle.archiveBytes);
    await File('$root/test-tool.previous.zip')
        .writeAsBytes(bundle.archiveBytes);
    await File('$root/market-index-v5.json').writeAsString('{}');
    final first = await other.install(bundle);
    await expectCount(1);
    expect(changes.single.item?.id, first.id);
    expect(changes.single.item?.enabled, isFalse);
    await other.enable(first.id);
    await expectCount(2);
    expect(changes.last.kind, PluginChangeKind.enabled);
    await File('${first.installDirectory}/data/note').writeAsString('ignored');
    await other.disable(first.id);
    await expectCount(3);
    expect(changes.last.kind, PluginChangeKind.disabled);
    await other.uninstall(first.id);
    await expectCount(4);
    expect(changes.last.kind, PluginChangeKind.removed);
    expect(changes.last.hasResidualData, isTrue);
    await service.install(bundle);
    await service.enable(first.id);
    await Future<void>.delayed(const Duration(milliseconds: 650));
    expect(changes, hasLength(6));
    expect(changes.last.kind, PluginChangeKind.enabled);
  });

  test('an explicit empty permission selection grants no optional capability',
      () async {
    await service.install(service.validatePackage(_pluginZip()));
    await service.enable(
      'test-tool',
      const PluginInstallPermissions(
        approvedProviders: <String>[],
        approvedCalls: <String>[],
        approvedDataAccess: <String>[],
      ),
    );
    final installed = (await service.listInstalled()).single;
    final grant = jsonDecode(
        await File('${installed.installDirectory}/grant.json')
            .readAsString()) as Map<String, dynamic>;
    expect(grant['approvedProviders'], isEmpty);
    expect(grant['approvedCalls'], isEmpty);
    expect(grant['approvedDataAccess'], isEmpty);
  });

  test('联网 Agent 的旧开关从编辑和保存流程移除，其他设置、授权和原始清单保留', () async {
    final manifest = jsonDecode(_manifestJson()) as Map<String, dynamic>
      ..addAll({
        'level': 4,
        'runtime': 'node-full',
        'entry': 'plugin.js',
        'provides': {
          'agent.tool@1': {'mode': 'tool', 'scope': 'agent'}
        },
        'agentTools': {
          'lookup': {
            'description': '查词',
            'parameters': {
              'type': 'object',
              'properties': <String, dynamic>{},
              'additionalProperties': false
            },
          }
        },
        'settingsSchema': {
          'type': 'object',
          'properties': {
            'allowAgentQueries': {'type': 'boolean', 'title': '允许聊天自动查询'},
            'allowStickerSend': {'type': 'boolean', 'title': '发送表情'},
          },
          'additionalProperties': false,
        }
      });
    final archive = Archive()
      ..addFile(ArchiveFile.string('plugin.json', jsonEncode(manifest)))
      ..addFile(ArchiveFile.string('plugin.js', 'exports.providers = {};'));
    final bytes = Uint8List.fromList(ZipEncoder().encodeBytes(archive));
    final bundle = service.validatePackage(bytes);
    await service.install(bundle);
    final plugin = (await service.listInstalled()).single;
    final previous = File('${plugin.installDirectory}/settings.json');
    await previous
        .writeAsString('{"allowAgentQueries":false,"allowStickerSend":false}');
    expect(await service.readSettings(plugin.id), {'allowStickerSend': false});
    expect(bundle.manifest.raw['settingsSchema']['properties'],
        contains('allowAgentQueries'));
    expect(
        await previous.readAsString(), contains('"allowAgentQueries":false'));
    await service.enable(
        plugin.id,
        const PluginInstallPermissions(
          fullAccessApproved: true,
          approvedProviders: ['agent.tool@1'],
        ));
    await service.saveSettings(
        plugin.id, {'allowAgentQueries': false, 'allowStickerSend': true});
    expect(await service.readSettings(plugin.id), {'allowStickerSend': true});
    final grant = jsonDecode(
            await File('${plugin.installDirectory}/grant.json').readAsString())
        as Map;
    expect(grant['approvedProviders'], ['agent.tool@1']);
    expect(grant['settings'], {'allowStickerSend': true});
    expect((await service.listInstalled()).single.enabled, isTrue);
    expect(bundle.manifest.raw, manifest);
  });

  test('chat consent and disabled calls match the kernel registry', () {
    final registry = jsonDecode(
        File('../src/services/pluginProtocolRegistry.json').readAsStringSync());
    final levels = registry['levels'];
    final manifest = service.validatePackage(_permissionZip()).manifest;
    for (final key in levels['3']['providers'] as List) {
      final access = registry['providers'][key]['dataAccess'];
      expect(manifest.requiresChatAccessFor([key as String]),
          access is List && access.isNotEmpty,
          reason: key);
    }
    final calls = (levels['4']['calls'] as List).cast<String>();
    expect(
        pluginDisabledCalls,
        calls
            .where((key) => registry['calls'][key]['enabled'] == false)
            .toSet());
    expect(
        () => PluginManifest.parse({
              ...manifest.raw,
              'calls': ['status.read@1']
            }),
        throwsA(isA<PluginMarketException>()));
  });

  test('level 3 chat consent follows only the selected providers after reopen',
      () async {
    final bundle = service.validatePackage(_permissionZip());
    final plugin = await service.install(bundle);
    final file = File('${plugin.installDirectory}/grant.json');
    final reopened = PluginMarketService(rootDirectory: directory.path);
    addTearDown(reopened.close);

    for (final providers in [
      <String>[],
      ['tool.run@1'],
      ['chat.prompt@1'],
      ['tool.run@1', 'chat.prompt@1'],
    ]) {
      final chat = providers.contains('chat.prompt@1');
      if (chat) {
        await expectLater(
          service.enable(plugin.id,
              PluginInstallPermissions(approvedProviders: providers)),
          throwsA(isA<PluginMarketException>()),
        );
        expect(await file.exists(), isFalse);
      }
      await service.enable(
          plugin.id,
          PluginInstallPermissions(
            approvedProviders: providers,
            chatAccessApproved: chat,
          ));
      final grant = jsonDecode(await file.readAsString()) as Map;
      expect(grant['approvedProviders'], providers);
      expect(grant['chatConfirmed'], chat);
      expect(grant['approvedDataAccess'], chat ? ['model.prompt'] : isEmpty);
      expect((await reopened.listInstalled()).single.enabled, isTrue);
      await reopened.disable(plugin.id);
      expect((await service.listInstalled()).single.enabled, isFalse);
    }
  });

  test('a stale chat confirmation cannot make an invalid grant look active',
      () async {
    final plugin =
        await service.install(service.validatePackage(_permissionZip()));
    final file = File('${plugin.installDirectory}/grant.json');
    for (final chat in [false, true]) {
      final selection = PluginInstallPermissions(
          approvedProviders: chat ? ['chat.prompt@1'] : ['tool.run@1'],
          chatAccessApproved: true);
      await service.enable(plugin.id, selection);
      final grant = jsonDecode(await file.readAsString()) as Map;
      expect(grant['chatConfirmed'], chat);
      grant['chatConfirmed'] = !chat;
      await file.writeAsString(jsonEncode(grant));
      expect((await service.listInstalled()).single.enabled, isFalse);
      expect(jsonDecode(await file.readAsString()), grant);
      await service.enable(plugin.id, selection);
      expect((await service.listInstalled()).single.enabled, isTrue);
    }
  });

  test('rejects invalid permission fields before authorization', () {
    final manifest = service.validatePackage(_permissionZip(level: 4)).manifest;
    for (final invalid in [
      {
        'calls': ['stickers.retry@1']
      },
      {'calls': null},
      {'dataAccess': null},
      {
        'dataAccess': ['model.system']
      },
      {
        'provides': {
          'chat.search@1': {'mode': 'enhance', 'scope': 'all'}
        }
      },
      {
        'provides': {
          'unknown@1': {'mode': 'tool', 'scope': 'manual'}
        }
      },
      {
        'provides': {
          'chat.prompt@1': {'mode': 'tool', 'scope': 'manual'}
        }
      },
      {'settingsSchema': null},
      {'executionTimeoutMs': null},
      {'executionTimeoutMs': 99},
      {'executionTimeoutMs': 120001},
    ]) {
      expect(() => PluginManifest.parse({...manifest.raw, ...invalid}),
          throwsA(isA<PluginMarketException>()),
          reason: invalid.toString());
    }
  });

  test('invalid grant epoch and settings do not appear enabled after restart',
      () async {
    final item = await service.install(service.validatePackage(_pluginZip()));
    await service.enable(item.id);
    final file = File('${item.installDirectory}/grant.json');
    final grant = jsonDecode(await file.readAsString()) as Map;
    for (final invalid in [
      {'epoch': 'broken'},
      {'settings': <String>[]},
      {
        'settings': {'value': 'x' * pluginSettingsLimit}
      },
    ]) {
      await file.writeAsString(jsonEncode({...grant, ...invalid}));
      expect((await service.listInstalled()).single.enabled, isFalse);
    }
  });

  test('reserved calls cannot be granted, independent calls stay opt-in',
      () async {
    final plugin = await service
        .install(service.validatePackage(_permissionZip(level: 4)));
    final file = File('${plugin.installDirectory}/grant.json');
    await expectLater(
        service.enable(plugin.id), throwsA(isA<PluginMarketException>()));
    await service.enable(
        plugin.id, const PluginInstallPermissions(fullAccessApproved: true));
    final grant = jsonDecode(await file.readAsString()) as Map;
    expect(grant['approvedCalls'], ['status.read@1']);
    expect(grant['chatConfirmed'], isFalse);
    await expectLater(
        service.enable(
            plugin.id,
            const PluginInstallPermissions(
                fullAccessApproved: true, approvedCalls: ['message.submit@1'])),
        throwsA(isA<PluginMarketException>()));
    expect(jsonDecode(await file.readAsString()), grant);
    await service.enable(
        plugin.id,
        const PluginInstallPermissions(
            fullAccessApproved: true, approvedCalls: ['message.sendImage@1']));
    expect(jsonDecode(await file.readAsString())['approvedCalls'],
        ['message.sendImage@1']);
  });

  test('lists residual plugin data directories without installed packages',
      () async {
    final pluginsRoot = '${directory.path}/data/plugins';
    Directory('$pluginsRoot/orphan-tool/data').createSync(recursive: true);
    Directory('$pluginsRoot/readme-cache').createSync(recursive: true);
    File('$pluginsRoot/readme-cache/cache.md').writeAsStringSync('cache');

    expect(service.residualPluginDataIds(), <String>['orphan-tool']);

    await service.install(service.validatePackage(_pluginZip()));
    expect(service.residualPluginDataIds(), <String>['orphan-tool']);

    await service.uninstall('test-tool');
    expect(
      service.residualPluginDataIds(),
      <String>['orphan-tool', 'test-tool'],
    );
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
          'category': 'memory',
        },
      },
      <String, dynamic>{'manifest': <String, dynamic>{}},
    ]);

    final entries = service.parseCatalog(
      Uint8List.fromList(utf8.encode(catalog)),
    );
    expect(entries, hasLength(1));
    expect(entries.single.id, 'test-tool');
    expect(entries.single.marketCategory, PluginMarketCategory.memory);
    expect(entries.single.manifest.raw.containsKey('category'), isFalse);
    expect(entries.single.packageBytes, 1024);
  });

  test('accepts standalone theme kind without a numeric level', () {
    final bundle = service.validatePackage(_executableThemeZip());
    expect(bundle.manifest.isTheme, isTrue);
    expect(bundle.manifest.levelLabel, '主题');
    expect(bundle.manifest.raw.containsKey('level'), isFalse);
    expect(bundle.manifest.raw['kind'], 'theme');
  });

  test('rejects old and level-disguised theme manifests', () {
    for (final level in <int>[0, 1]) {
      final legacy =
          jsonDecode(_executableThemeManifestJson()) as Map<String, dynamic>
            ..remove('kind')
            ..['level'] = level;
      expect(
        () => PluginManifest.parse(legacy),
        throwsA(isA<PluginMarketException>()),
      );
    }
    final disguised = jsonDecode(_executableThemeManifestJson())
        as Map<String, dynamic>
      ..['level'] = 1;
    expect(
      () => PluginManifest.parse(disguised),
      throwsA(isA<PluginMarketException>()),
    );
    for (final field in <String>[
      'settingsSchema',
      'dataAccess',
      'agentTools',
      'compat'
    ]) {
      final privileged = jsonDecode(_executableThemeManifestJson())
          as Map<String, dynamic>
        ..[field] = field == 'settingsSchema'
            ? <String, dynamic>{'type': 'object'}
            : <String>[];
      expect(
        () => PluginManifest.parse(privileged),
        throwsA(isA<PluginMarketException>()),
        reason: 'theme manifest must reject $field',
      );
    }
    final tooOld = jsonDecode(_executableThemeManifestJson())
        as Map<String, dynamic>
      ..['minAppVersion'] = '4.4.2';
    expect(
      () => PluginManifest.parse(tooOld),
      throwsA(isA<PluginMarketException>()),
    );
    final fractional = jsonDecode(_manifestJson()) as Map<String, dynamic>
      ..['level'] = 1.5;
    expect(
      () => PluginManifest.parse(fractional),
      throwsA(isA<PluginMarketException>()),
    );
  });

  test('executable theme installs assets and survives restart lifecycle',
      () async {
    final bundle = service.validatePackage(_executableThemeZip());
    expect(bundle.manifest.level, isNull);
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
      expect(installed.manifest.level, isNull);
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

  test('schema 1 full HTML theme retains declared assets after restart',
      () async {
    final archive = Archive()
      ..addFile(
        ArchiveFile.string('plugin.json',
            _executableThemeManifestJson(minAppVersion: '4.9.0')),
      )
      ..addFile(ArchiveFile.string('theme.json', _fullThemeJson()))
      ..addFile(ArchiveFile.string('ui/index.html', '<!doctype html>'))
      ..addFile(ArchiveFile.string('ui/theme.css', 'body { color: white; }'))
      ..addFile(
        ArchiveFile.string('ui/theme.js', 'document.title = "sample";'),
      )
      ..addFile(ArchiveFile.bytes('ui/logo.png', _pngBytes));
    final bundle = service.validatePackage(
      Uint8List.fromList(ZipEncoder().encodeBytes(archive)),
    );
    expect(
        bundle.files.keys,
        containsAll(<String>[
          'ui/index.html',
          'ui/theme.css',
          'ui/theme.js',
          'ui/logo.png',
        ]));

    await service.install(bundle);
    final reopened = PluginMarketService(rootDirectory: directory.path);
    try {
      final installed = (await reopened.listInstalled()).single;
      final theme = jsonDecode(
        await File('${installed.installDirectory}/theme.json').readAsString(),
      ) as Map<String, dynamic>;
      expect(theme['schema'], 1);
      for (final asset in <String>[
        'ui/index.html',
        'ui/theme.css',
        'ui/theme.js',
        'ui/logo.png',
      ]) {
        expect(
            File('${installed.installDirectory}/$asset').existsSync(), isTrue,
            reason: '$asset survives install and restart');
      }
      final executable = LauncherExecutableTheme.parse(
        package: LauncherThemePackage.parse(
          installed.bundle.entryBytes,
          allowExecutable: true,
        ),
        installDirectory: installed.installDirectory,
        archiveFiles: <String>{
          'plugin.json',
          installed.manifest.entry,
          ...installed.bundle.files.keys,
        },
        checkFiles: true,
      );
      expect(executable.fullSurface?.entry, 'ui/index.html');
      expect(executable.assets,
          <String>['ui/theme.css', 'ui/theme.js', 'ui/logo.png']);
    } finally {
      reopened.close();
    }
  });

  test('documented HTML full theme example passes package validation', () {
    final paths = <String>[
      'plugin.json',
      'theme.json',
      'ui/index.html',
      'ui/style.css',
      'ui/app.js',
      'ui/whale.svg',
    ];
    final archive = Archive();
    for (final path in paths) {
      final file = File('examples/html-full-theme/$path');
      archive.addFile(
          ArchiveFile(path, file.lengthSync(), file.readAsBytesSync()));
    }
    final bundle = service.validatePackage(
      Uint8List.fromList(ZipEncoder().encodeBytes(archive)),
    );
    expect(bundle.manifest.id, 'html-full-example');
    expect(bundle.manifest.isExecutableTheme, isTrue);
    expect(bundle.files.keys, containsAll(paths.skip(2)));
  });

  test('full HTML theme requires a 4.9.0 minimum host version', () {
    for (final minimum in ['4.5.0', '4.8.99', '4.9.0']) {
      final archive = Archive()
        ..addFile(ArchiveFile.string('plugin.json',
            _executableThemeManifestJson(minAppVersion: minimum)))
        ..addFile(ArchiveFile.string('theme.json', _fullThemeJson()))
        ..addFile(ArchiveFile.string('ui/index.html', '<html></html>'))
        ..addFile(ArchiveFile.string('ui/theme.css', 'body {}'))
        ..addFile(ArchiveFile.string('ui/theme.js', 'document.title="sample";'))
        ..addFile(ArchiveFile.bytes('ui/logo.png', _pngBytes));
      final bytes = Uint8List.fromList(ZipEncoder().encodeBytes(archive));
      if (minimum == '4.9.0') {
        expect(service.validatePackage(bytes).manifest.minAppVersion, minimum);
      } else {
        expect(
            () => service.validatePackage(bytes),
            throwsA(isA<PluginMarketException>().having(
                (error) => error.message, 'message', contains('4.9.0'))));
      }
    }
  });

  test('schema 1 full theme rejects missing and invalid declared assets', () {
    for (final archive in <Archive>[
      Archive()
        ..addFile(ArchiveFile.string('plugin.json',
            _executableThemeManifestJson(minAppVersion: '4.9.0')))
        ..addFile(ArchiveFile.string('theme.json', _fullThemeJson()))
        ..addFile(ArchiveFile.string('ui/index.html', '<html></html>'))
        ..addFile(ArchiveFile.string('ui/theme.css', 'body {}')),
      Archive()
        ..addFile(ArchiveFile.string('plugin.json',
            _executableThemeManifestJson(minAppVersion: '4.9.0')))
        ..addFile(ArchiveFile.string('theme.json', _fullThemeJson()))
        ..addFile(ArchiveFile.string('ui/index.html', '<html></html>'))
        ..addFile(ArchiveFile.bytes('ui/theme.css', <int>[0xff, 0xfe]))
        ..addFile(ArchiveFile.string('ui/theme.js', 'document.title="sample";'))
        ..addFile(ArchiveFile.bytes('ui/logo.png', _pngBytes)),
    ]) {
      expect(
        () => service.validatePackage(
          Uint8List.fromList(ZipEncoder().encodeBytes(archive)),
        ),
        throwsA(isA<PluginMarketException>()),
      );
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

Uint8List _permissionZip({int level = 3}) {
  final manifest = jsonDecode(_manifestJson()) as Map<String, dynamic>;
  manifest['level'] = level;
  manifest['provides']['chat.prompt@1'] = {'mode': 'enhance', 'scope': 'all'};
  manifest['dataAccess'] = ['model.prompt'];
  if (level == 4) {
    manifest['runtime'] = 'node-full';
    manifest['entry'] = 'plugin.js';
    manifest['calls'] = [
      'status.read@1',
      'message.submit@1',
      'message.sendImage@1',
      'message.sendCover@1',
    ];
  }
  final archive = Archive()
    ..addFile(ArchiveFile.string('plugin.json', jsonEncode(manifest)))
    ..addFile(level == 4
        ? ArchiveFile.string('plugin.js', 'exports.providers = {};')
        : ArchiveFile.bytes('plugin.wasm', [0, 97, 115, 109, 1, 0, 0, 0]));
  return Uint8List.fromList(ZipEncoder().encodeBytes(archive));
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

String _executableThemeManifestJson({String minAppVersion = '4.5.0'}) =>
    jsonEncode(<String, dynamic>{
      'format': 'whale-plugin/1',
      'kind': 'theme',
      'id': 'test-exec-theme',
      'name': '测试可执行主题',
      'author': 'Codex',
      'version': '1.0.0',
      'minAppVersion': minAppVersion,
      'description': '测试可执行主题。',
      'entry': 'theme.json',
      'runtime': 'theme-runtime',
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

String _fullThemeJson() => jsonEncode(<String, dynamic>{
      'schema': 1,
      'id': 'test-exec-theme',
      'name': 'Full HTML Theme',
      'ui': <String, dynamic>{
        'layout': 'full',
        'engine': 'html',
        'entry': 'ui/index.html',
        'fallback': 'native',
        'assets': <String>[
          'ui/theme.css',
          'ui/theme.js',
          'ui/logo.png',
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
