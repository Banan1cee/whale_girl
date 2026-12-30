import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/theme/theme_startup_guard.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/data/theme/launcher_executable_theme.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/data/theme/theme_storage.dart';
import 'package:whale_launcher/data/theme/theme_web_document.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';

Uint8List _package(String id, String layout, [String version = '1.0.0']) {
  final manifest = <String, dynamic>{
    'format': 'whale-plugin/1',
    'kind': 'theme',
    'id': id,
    'name': id,
    'author': 'Tests',
    'version': version,
    'minAppVersion': layout == 'full' ? '4.9.0' : '4.5.0',
    'description': 'Distribution validation',
    'entry': 'theme.json',
    'runtime': 'theme-runtime',
  };
  final ui = layout == 'full'
      ? <String, dynamic>{
          'layout': 'full',
          'engine': 'html',
          'entry': 'ui/full.html',
          'script': 'ui/app.js',
          'fallback': 'native',
          'assets': <String>[],
        }
      : layout == 'partial'
          ? <String, dynamic>{
              'surfaces': [
                {
                  'pages': ['settings'],
                  'engine': 'html',
                  'entry': 'ui/$layout.html',
                  'script': 'ui/app.js',
                  'mode': layout == 'light' ? 'overlay' : 'replace',
                }
              ],
            }
          : <String, dynamic>{};
  final theme = <String, dynamic>{
    'schema': 1,
    'id': id,
    'name': id,
    'version': version,
    'type': layout,
    'colors': {
      'accent': '#2456B8',
      'background': '#F4F6F8',
      'surface': '#FFFFFF',
      'text': '#19242F',
      'muted': '#536171',
      'border': '#CDD4DD',
      'field': '#FFFFFF',
    },
    'permissions': layout == 'light' ? <String>[] : ['storage'],
    'ui': ui,
  };
  final zip = Archive()
    ..addFile(ArchiveFile.string('plugin.json', jsonEncode(manifest)))
    ..addFile(ArchiveFile.string('theme.json', jsonEncode(theme)));
  if (layout != 'light') {
    zip
      ..addFile(ArchiveFile.string(
          'ui/$layout.html', '<html><body>$layout</body></html>'))
      ..addFile(ArchiveFile.string('ui/app.js', 'window.ready = true;'));
  }
  return Uint8List.fromList(ZipEncoder().encodeBytes(zip));
}

class _MappedHttpsClient extends http.BaseClient {
  _MappedHttpsClient(this.server);
  final HttpServer server;
  final http.Client inner = http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final local = request.url.replace(
      scheme: 'http',
      host: '127.0.0.1',
      port: server.port,
    );
    final mapped = http.Request(request.method, local)
      ..followRedirects = request.followRedirects
      ..maxRedirects = request.maxRedirects
      ..persistentConnection = request.persistentConnection
      ..headers.addAll(request.headers);
    if (request is http.Request) mapped.bodyBytes = request.bodyBytes;
    return inner.send(mapped);
  }

  @override
  void close() => inner.close();
}

void main() {
  test('a theme larger than one MiB is not rejected as a persona', () async {
    final root = await Directory.systemTemp.createTemp('theme-large-');
    final market = PluginMarketService(rootDirectory: root.path);
    try {
      final archive =
          ZipDecoder().decodeBytes(_package('large-theme', 'partial'));
      archive.addFile(ArchiveFile.noCompress(
          'ui/app.js', 1100000, Uint8List(1100000)..fillRange(0, 1100000, 32)));
      final bytes = ZipEncoder().encodeBytes(archive);
      expect(bytes.length, greaterThan(1024 * 1024));
      expect(market.localPersona(bytes), isNull);
      final local =
          await market.inspectLocalPackage(bytes, hostVersion: '4.10.0');
      expect(local.bundle!.manifest.id, 'large-theme');
      expect(local.persona, isNull);
      expect(local.sticker, isNull);
    } finally {
      market.close();
      await root.delete(recursive: true);
    }
  });

  test('installed theme activation does not scan unrelated archives', () async {
    final root = await Directory.systemTemp.createTemp('target-theme-');
    final market = _CountingMarket(root.path);
    final controller = LauncherAppController(
        platform: LauncherPlatform(root.path, environment: const {}),
        pluginMarket: market);
    try {
      final item = await market
          .install(market.validatePackage(_package('chosen-theme', 'partial')));
      market.scans = 0;
      await controller.applyThemePackage(item.id, item.bundle.entryBytes);
      expect(market.scans, 0);
      expect(
          controller.activeExecutableTheme!.surfaceFor('settings'), isNotNull);
      File('${item.installDirectory}/ui/app.js').writeAsStringSync('changed');
      await expectLater(
          controller.applyThemePackage(item.id, item.bundle.entryBytes),
          throwsA(isA<LauncherThemeException>()));
    } finally {
      controller.dispose();
      await root.delete(recursive: true);
    }
  });

  group('live theme replacement', () {
    late Directory root;
    late _CountingMarket market;
    late LauncherAppController c;
    late ThemeStartupGuard guard;
    late LauncherThemeStore store;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('live-theme-');
      market = _CountingMarket(root.path);
      final platform = LauncherPlatform(root.path, environment: const {});
      // 重启后的控制器也必须使用安装时的临时数据目录。
      expect(platform.dataDirectory, market.dataDirectory);
      guard = ThemeStartupGuard(platform.dataDirectory);
      store = LauncherThemeStore(platform.dataDirectory);
      c = LauncherAppController(
          platform: platform, pluginMarket: market, themeStartupGuard: guard);
    });
    tearDown(() async {
      c.dispose();
      await root.delete(recursive: true);
    });
    Future<InstalledPlugin> install(String layout,
            [String version = '1.0.0']) =>
        market.install(
            market.validatePackage(_package('live-theme', layout, version)),
            replaceExisting: true);
    Future<void> apply(InstalledPlugin item) =>
        c.applyThemePackage(item.id, item.bundle.entryBytes,
            packageSha256: item.bundle.packageSha256);

    test('install and update avoid scanning every archive', () async {
      await install('partial');
      await install('partial', '1.1.0');
      expect(market.scans, 0);
    });
    test('a failed replacement preserves the last confirmed theme on restart',
        () async {
      final original = await install('partial');
      await apply(original);
      final update = await install('full', '1.1.0');
      final failed =
          expectLater(apply(update), throwsA(isA<LauncherThemeException>()));
      await _waitForCandidate(c);
      c.rejectPendingTheme(c.pendingTheme!);
      await failed;
      expect(c.activeExecutableTheme!.packageSha256,
          original.bundle.packageSha256);
      expect(store.loadSelection()!.package.version, '1.0.0');
      expect(guard.needsRecovery, isFalse);
    });
    test('a same-version script update cannot bypass confirmation on restart',
        () async {
      final original = await install('partial');
      await apply(original);
      final archive = ZipDecoder().decodeBytes(original.bundle.archiveBytes)
        ..addFile(ArchiveFile.string('ui/app.js', 'window.ready = 2;'));
      final next = await market.install(
          market.validatePackage(ZipEncoder().encodeBytes(archive)),
          replaceExisting: true);
      expect(original.bundle.entryBytes, orderedEquals(next.bundle.entryBytes));
      expect(next.bundle.packageSha256, isNot(original.bundle.packageSha256));
      expect(c.isCurrentTheme(next), isFalse);
      expect(
          store.loadSelection()?.packageSha256, original.bundle.packageSha256);
      final reopened = LauncherAppController(platform: c.platform);
      try {
        await reopened.restoreThemeSelection();
        expect(reopened.activeExecutableTheme?.packageSha256,
            original.bundle.packageSha256);
        expect(reopened.isCurrentTheme(next), isFalse);
        await apply(next);
        await reopened.restoreThemeSelection();
        expect(reopened.activeExecutableTheme?.packageSha256,
            next.bundle.packageSha256);
        expect(reopened.isCurrentTheme(next), isTrue);
      } finally {
        reopened.dispose();
      }
    });
    test(
        'a missing pinned version falls back to built-in without executing another package',
        () async {
      final original = await install('partial');
      await apply(original);
      await install('partial', '1.1.0');
      await File('${market.pluginsRoot}/live-theme.previous.zip').delete();
      await c.restoreThemeSelection();
      expect(c.activeTheme, isNull);
      expect(c.activeExecutableTheme, isNull);
    });
    test('an unpinned legacy selection is verified and pinned once', () async {
      final item = await install('partial');
      await store.save(item.bundle.theme!, pluginId: item.id);
      await c.restoreThemeSelection();
      expect(c.isCurrentTheme(item), isTrue);
      expect(store.loadSelection()?.packageSha256, item.bundle.packageSha256);
      final json = jsonDecode(await File(store.path).readAsString());
      json['packageSha256'] = 'broken';
      await File(store.path).writeAsString(jsonEncode(json));
      expect(store.loadSelection(), isNull);
    });
    test('a clear while verification is in flight wins', () async {
      final original = await install('partial');
      final attempt =
          expectLater(apply(original), throwsA(isA<LauncherThemeException>()));
      await c.clearThemePackage();
      await attempt;
      expect(c.activeTheme, isNull);
      expect(store.loadSelection(), isNull);
    });
    test('uninstall through another page deactivates a running theme',
        () async {
      final original = await install('partial');
      await apply(original);
      await market.uninstall(original.id);
      for (var i = 0; i < 100 && store.loadSelection() != null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(c.activeTheme, isNull);
      expect(store.loadSelection(), isNull);
    });
    test('late ready from a replaced candidate cannot activate it', () async {
      final item = await install('full');
      final failed =
          expectLater(apply(item), throwsA(isA<LauncherThemeException>()));
      await _waitForCandidate(c);
      final stale = c.pendingTheme!;
      await install('full', '1.1.0');
      await c.confirmPendingTheme(stale);
      await failed;
      expect(c.pendingTheme, isNull);
      expect(c.activeTheme, isNull);
      expect(store.loadSelection(), isNull);
    });
  });

  test('WebView keeps the verified resources across an on-disk change',
      () async {
    final root = await Directory.systemTemp.createTemp('theme-resources-');
    final controller = LauncherAppController(
        platform: LauncherPlatform(root.path, environment: const {}));
    try {
      final market = controller.pluginMarket;
      final archive =
          ZipDecoder().decodeBytes(_package('cached-theme', 'full'));
      final data =
          jsonDecode(utf8.decode(archive.findFile('theme.json')!.content));
      data['ui']['assets'] = ['ui/style.css'];
      archive.addFile(ArchiveFile.string('theme.json', jsonEncode(data)));
      archive.addFile(ArchiveFile.string('ui/style.css', 'body{color:red}'));
      final item = await market
          .install(market.validatePackage(ZipEncoder().encodeBytes(archive)));
      final activation =
          controller.applyThemePackage(item.id, item.bundle.entryBytes);
      await _waitForCandidate(controller);
      final theme = controller.pendingTheme!;
      final doc = ThemeWebDocument(theme, theme.fullSurface!.entry);
      await controller.confirmPendingTheme(theme);
      await activation;
      File('${item.installDirectory}/ui/style.css')
          .writeAsStringSync('changed');
      final css = await doc.respond(doc.url.resolve('style.css?v=1'));
      expect(utf8.decode(css.data!), 'body{color:red}');
      expect((await doc.respond(doc.url.resolve('../plugin.json'))).statusCode,
          403);
    } finally {
      controller.dispose();
      await root.delete(recursive: true);
    }
  });

  test(
      'trusted HTTPS catalog and package can be transported by a local HTTP server',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var version = '1.0.0';
    var corrupt = false;
    final packages = {
      '1.0.0': _package('local-http-theme', 'full', '1.0.0'),
      '2.0.0': _package('local-http-theme', 'full', '2.0.0'),
    };
    String catalog() {
      final bytes = packages[version]!;
      return jsonEncode([
        {
          'manifest': {
            'format': 'whale-plugin/1',
            'kind': 'theme',
            'id': 'local-http-theme',
            'name': 'local-http-theme',
            'author': 'Tests',
            'version': version,
            'minAppVersion': '4.9.0',
            'description': 'Distribution validation',
            'entry': 'theme.json',
            'runtime': 'theme-runtime',
          },
          'package': {
            'path': 'packages/local-http-theme-$version.zip',
            'download':
                'https://raw.githubusercontent.com/example/themes/main/packages/local-http-theme-$version.zip',
            'sha256': sha256.convert(bytes).toString(),
            'bytes': bytes.length,
          }
        }
      ]);
    }

    server.listen((request) async {
      if (request.uri.path.endsWith('/index-v5.json')) {
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(catalog());
      } else if (request.uri.path.endsWith('.zip')) {
        final bytes = packages[version]!;
        final responseBytes = corrupt ? Uint8List(bytes.length) : bytes;
        request.response
          ..statusCode = 200
          ..headers.contentLength = responseBytes.length
          ..add(responseBytes);
      } else {
        request.response.statusCode = 404;
      }
      await request.response.close();
    });
    final root = await Directory.systemTemp.createTemp('theme-http-');
    final client = _MappedHttpsClient(server);
    final service = PluginMarketService(
      rootDirectory: root.path,
      client: client,
      catalogUrl:
          'https://raw.githubusercontent.com/example/themes/main/index-v5.json',
    );
    try {
      final entry = (await service.catalog(force: true)).single;
      final installed =
          await service.install(await service.downloadPackage(entry));
      expect(installed.id, 'local-http-theme');
      expect(installed.bundle.manifest.version, '1.0.0');
      expect((await service.listInstalled()).single.id, 'local-http-theme');
      final prefs = ThemeStorage(root.path, 'local-http-theme');
      await prefs.set('compact', true);
      version = '2.0.0';
      final update = (await service.catalog(force: true)).single;
      corrupt = true;
      await expectLater(service.downloadPackage(update),
          throwsA(isA<PluginMarketException>()));
      expect((await service.listInstalled()).single.bundle.manifest.version,
          '1.0.0');
      expect(await prefs.get('compact'), true);
      corrupt = false;
      await service.install(await service.downloadPackage(update),
          replaceExisting: true);
      expect((await service.listInstalled()).single.bundle.manifest.version,
          '2.0.0');
      expect(await prefs.get('compact'), true);
      await service.rollbackTheme('local-http-theme');
      expect((await service.listInstalled()).single.bundle.manifest.version,
          '1.0.0');
      expect(await prefs.get('compact'), true);
    } finally {
      service.close();
      await server.close(force: true);
      await root.delete(recursive: true);
    }
  });

  test('light, partial and full layouts install, reopen, parse, and uninstall',
      () async {
    final root = await Directory.systemTemp.createTemp('theme-layouts-');
    final service = PluginMarketService(rootDirectory: root.path);
    PluginMarketService? reopened;
    try {
      final light = LauncherThemePackage.parse(
          utf8.encode(jsonEncode({
            'schema': 1,
            'id': 'layout-light-theme',
            'name': 'layout-light-theme',
            'type': 'light',
            'colors': {'accent': '#2456B8'},
          })),
          allowExecutable: true);
      expect(light.runtime, isEmpty);
      for (final layout in ['light', 'partial', 'full']) {
        if (layout == 'light') continue;
        final id = 'layout-$layout-theme';
        final bundle = service.validatePackage(_package(id, layout));
        await service.install(bundle);
      }
      reopened = PluginMarketService(rootDirectory: root.path);
      final installed = await reopened.listInstalled();
      expect(
          installed.map((item) => item.id),
          containsAll([
            'layout-partial-theme',
            'layout-full-theme',
          ]));
      for (final item in installed) {
        final package = LauncherThemePackage.parse(item.bundle.entryBytes,
            allowExecutable: true);
        final executable = LauncherExecutableTheme.parse(
          package: package,
          installDirectory: item.installDirectory,
          archiveFiles: {
            'plugin.json',
            item.manifest.entry,
            ...item.bundle.files.keys,
          },
          checkFiles: true,
        );
        expect(executable.surfaces, isNotEmpty, reason: item.id);
        if (item.id.endsWith('full-theme')) {
          expect(executable.fullSurface, isNotNull);
        } else {
          expect(executable.fullSurface, isNull);
        }
      }
      for (final item in installed) {
        await reopened.uninstall(item.id);
      }
      expect(await reopened.listInstalled(), isEmpty);
    } finally {
      reopened?.close();
      service.close();
      await root.delete(recursive: true);
    }
  });

  test('theme switching changes launcher state without lifecycle restart calls',
      () async {
    final root =
        await Directory.systemTemp.createTemp('theme-switch-lifecycle-');
    final controller = LauncherAppController(
        platform: LauncherPlatform(root.path, environment: const {}));
    try {
      final market = controller.pluginMarket;
      final bundle =
          market.validatePackage(_package('light-switch', 'partial'));
      final installed = await market.install(bundle);
      await controller.applyThemePackage(
          'light-switch', installed.bundle.entryBytes,
          installDirectory: installed.installDirectory);
      expect(controller.activeThemePluginId, 'light-switch');
      expect(controller.starting, isFalse);
      expect(controller.shuttingDown, isFalse);
    } finally {
      controller.dispose();
      await root.delete(recursive: true);
    }
  });
}

class _CountingMarket extends PluginMarketService {
  _CountingMarket(String root) : super(rootDirectory: root);
  int scans = 0;

  @override
  Future<List<InstalledPlugin>> listInstalled() {
    scans++;
    return super.listInstalled();
  }
}

Future<void> _waitForCandidate(LauncherAppController controller) async {
  for (var i = 0; i < 500 && controller.pendingTheme == null; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(controller.pendingTheme, isNotNull);
}
