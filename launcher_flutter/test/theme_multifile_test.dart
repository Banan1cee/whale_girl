import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/theme/theme_bridge.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/data/theme/launcher_executable_theme.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/data/theme/theme_web_document.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/platform/linux_host_platform.dart';
import 'package:whale_launcher/platform/macos_host_platform.dart';

const _files = {
  'ui/index.htm': '<html><head></head><body>你好</body></html>',
  'ui/app.mjs': 'import "./more.mjs";',
  'ui/more.mjs': 'export const ready = true;',
  'ui/style.css': 'body{color:navy}',
  'ui/view.html': '<h1>首页</h1>',
  'ui/state.json': '{"name":"鲸鲸"}',
  'ui/title.txt': '鲸鲸',
  'ui/font.otf': 'font',
  'ui/sky.avif': 'image',
  'ui/app.ico': 'icon',
};

Uint8List _zip(
    {String kind = 'full',
    String engine = 'webview2',
    String minVersion = '4.10.0',
    List<String>? assets,
    Map<String, String> files = _files}) {
  const id = 'modular-test';
  final manifest = {
    'format': 'whale-plugin/1',
    'id': id,
    'kind': 'theme',
    'name': '主题',
    'version': '1.0.0',
    'author': 'Tests',
    'runtime': 'theme-runtime',
    'entry': 'theme.json',
    'minAppVersion': minVersion,
  };
  final theme = {
    'schema': 1,
    'id': id,
    'name': '主题',
    if (kind != 'wallpaper' && minVersion == '4.10.0')
      'dialog': {
        'title': {'text': '</script><b>弹窗 & 标题</b>'},
        'confirm': {'text': '继续'}
      },
    if (kind == 'wallpaper') 'background': {'html': 'ui/index.htm'},
    'ui': {
      if (kind == 'full') ...{
        'engine': engine,
        'layout': 'full',
        'entry': 'ui/index.htm',
        'fallback': 'native'
      },
      if (kind == 'partial')
        'surfaces': [
          {'engine': engine, 'page': 'settings', 'entry': 'ui/index.htm'},
          {'engine': 'html', 'page': 'status', 'entry': 'ui/index.htm'},
        ],
      'assets': assets ?? files.keys.skip(1).toList(),
    }
  };
  final archive = Archive()
    ..addFile(ArchiveFile.string('plugin.json', jsonEncode(manifest)))
    ..addFile(ArchiveFile.string('theme.json', jsonEncode(theme)));
  for (final entry in files.entries) {
    archive.addFile(ArchiveFile.string(entry.key, entry.value));
  }
  return ZipEncoder().encodeBytes(archive);
}

void main() {
  late Directory root;
  late LauncherAppController controller;
  late PluginMarketService market;

  setUp(() {
    root = Directory.systemTemp.createTempSync('theme-multi-');
    // 避免 Linux 默认数据目录和外部 WHALE_DATA_HOME 串用其他测试的安装记录。
    controller = LauncherAppController(
        platform: LauncherPlatform(root.path, environment: const {}));
    market = controller.pluginMarket;
    expect(market.dataDirectory, startsWith(root.path));
  });
  tearDown(() async {
    controller.dispose();
    await root.delete(recursive: true);
  });

  test('standalone author example installs locally and ZIP declares 4.10',
      () async {
    final guide = File('docs/theme-self-draw.md').readAsStringSync();
    final raw =
        guide.split('## 全局弹窗').last.split('~~~json')[1].split('~~~').first;
    final file = File('${root.path}/evening-dialog.json')
      ..writeAsStringSync(raw);
    final unpacked = (await market.inspectLocalPackage(file.readAsBytesSync(),
            fileName: file.path, hostVersion: '4.10.0'))
        .bundle!;
    expect(unpacked.theme!.dialogStyle.string('borderStyle'), 'double');
    expect(unpacked.manifest.minAppVersion, '4.10.0');
    final archive = Archive()
      ..addFile(ArchiveFile.string(
          'plugin.json',
          jsonEncode({
            'format': 'whale-plugin/1',
            'kind': 'theme',
            'id': 'evening-dialog',
            'name': '夜航',
            'version': '1.0.0',
            'author': 'Test',
            'entry': 'theme.json',
            'runtime': 'theme-runtime',
            'minAppVersion': '4.9.3'
          })))
      ..addFile(ArchiveFile.string('theme.json', raw));
    expect(
        () => market.validatePackage(ZipEncoder().encodeBytes(archive)),
        throwsA(isA<PluginMarketException>()
            .having((e) => e.message, 'reason', contains('4.10.0'))));
  });

  test('only empty directory records for declared theme resources are accepted',
      () {
    Uint8List withFolder(String folder) {
      final archive = ZipDecoder().decodeBytes(_zip());
      archive.addFile(ArchiveFile.directory(folder));
      return ZipEncoder().encodeBytes(archive);
    }

    final bundle = market.validatePackage(withFolder('ui/'));
    expect(bundle.files.keys, unorderedEquals(_files.keys));
    for (final folder in ['unknown/', '../', 'ui/../', 'ui//', 'UI/']) {
      expect(() => market.validatePackage(withFolder(folder)),
          throwsA(isA<PluginMarketException>()),
          reason: folder);
    }
  });

  for (final failure in const {
    '0': 'WebKit',
    'missing-sandbox': 'xdg-dbus-proxy',
  }.entries) {
    test('Linux 缺少 ${failure.value} 时保留原生界面', () async {
      final app = LauncherAppController(
        platform: LauncherPlatform(root.path,
            hostPlatform: LinuxHostPlatform(),
            environment: {
              'WHALE_DATA_HOME': '${root.path}/data',
              'WHALE_LINUX_WEBVIEW': failure.key,
            }),
      );
      addTearDown(app.dispose);
      for (final kind in ['full', 'partial', 'wallpaper']) {
        final theme =
            market.validatePackage(_zip(kind: kind, engine: 'html')).theme!;
        expect(
          () => app.validateThemeCompatibility(theme),
          throwsA(isA<LauncherThemeException>()
              .having((e) => e.toString(), '原因', contains(failure.value))),
        );
        await LauncherThemeStore(app.platform.dataDirectory)
            .save(theme, pluginId: theme.id);
        await app.restoreThemeSelection();
        expect(app.themeRecovery, isTrue);
        expect(app.activeTheme, isNull);
      }
      expect(app.pendingTheme, isNull);
    });
  }

  for (final platform in [LinuxHostPlatform(), MacOSHostPlatform()]) {
    test(
        '${platform.runtimeType} accepts HTML and declines explicit WebView2 before switching',
        () async {
      final c = LauncherAppController(
          platform: LauncherPlatform(root.path,
              hostPlatform: platform,
              environment: {'WHALE_DATA_HOME': '${root.path}/data'}));
      try {
        final base = market.validatePackage(_zip(engine: 'html')).theme!;
        c.validateThemeCompatibility(base);
        c.activeTheme = base;
        final specific = market.validatePackage(_zip());
        await expectLater(
            c.applyThemePackage(specific.manifest.id, specific.entryBytes),
            throwsA(isA<LauncherThemeException>()));
        expect(c.activeTheme, same(base));
        expect(c.pendingTheme, isNull);
      } finally {
        c.dispose();
      }
    });
  }

  for (final kind in ['full', 'partial', 'wallpaper']) {
    test('$kind uses shared relative modules and declared media offline',
        () async {
      final bundle = await market.validatePackageAsync(_zip(kind: kind),
          hostVersion: '4.10.0');
      final package = bundle.theme!;
      expect(package.supportsHost(platform: 'windows', sdkVersion: '1.1.0'),
          isTrue);
      expect(package.supportsHost(platform: 'linux', sdkVersion: '1.1.0'),
          kind == 'wallpaper');
      await market.install(bundle);
      final item = await market.findInstalled(package.id, prepareTheme: true);
      final theme = item!.preparedTheme!;
      if (kind == 'partial') {
        expect(theme.surfaceFor('settings')?.engine,
            LauncherThemeSurfaceEngine.html);
        expect(theme.surfaceFor('status')?.entry, 'ui/index.htm');
      }
      final html = utf8.decode(theme.documents['ui/index.htm']!);
      expect(html, contains("connect-src 'none'"));
      expect(html.contains('window.whale'), kind != 'wallpaper');
      if (kind != 'wallpaper') {
        expect(html, isNot(contains('</script><b>弹窗')));
        expect(html, contains(r'\u003c/script\u003e\u003cb\u003e弹窗 \u0026 标题'));
        expect(html, contains('"text":"继续"'));
        expect(html, isNot(contains('window.whalePreviewDialog||{}')));
      }
      final doc = ThemeWebDocument(theme, 'ui/index.htm');
      for (final mime in {
        'app.mjs': 'text/javascript',
        'more.mjs': 'text/javascript',
        'style.css': 'text/css',
        'sky.avif': 'image/avif',
        'app.ico': 'image/x-icon',
        'font.otf': 'font/otf'
      }.entries) {
        final response = await doc.respond(doc.url.resolve(mime.key));
        expect(response.statusCode, 200);
        expect(response.contentType, startsWith(mime.value));
        expect(utf8.decode(response.data!), _files['ui/${mime.key}']);
      }
      for (final path in [
        'view.html',
        'state.json',
        '../theme.json',
        'https://example.invalid/ui/app.mjs',
        'file:///ui/more.mjs'
      ]) {
        expect((await doc.respond(doc.url.resolve(path))).statusCode, 403);
      }
    });
  }
  for (final platform in ['windows', 'linux', 'macos']) {
    test('portable HTML on $platform resolves a verified resource snapshot',
        () async {
      final bundle = market.validatePackage(_zip(engine: 'html'));
      expect(
          bundle.theme!.supportsHost(platform: platform, sdkVersion: '1.1.0'),
          isTrue);
      await market.install(bundle);
      final item =
          await market.findInstalled(bundle.manifest.id, prepareTheme: true);
      final theme = item!.preparedTheme!;
      final doc = ThemeWebDocument(theme, 'ui/index.htm', platform: platform);
      final other = ThemeWebDocument(theme, 'ui/index.htm', platform: platform);
      await market.uninstall(item.id);
      Future<Uint8List> read(Uri url) async => doc.origin.usesWebView2
          ? (await doc.respond(url)).data!
          : doc.respondCustom(url).data;
      expect(utf8.decode(await read(doc.url)), contains('你好'));
      expect(utf8.decode(await read(doc.url.resolve('more.mjs'))),
          _files['ui/more.mjs']);
      expect(await read(other.url.resolve('more.mjs')), isEmpty);
      expect(await read(doc.url.resolve('../plugin.json')), isEmpty);
      expect(await read(doc.url.resolve('view.html')), isEmpty);
      expect(await read(Uri.file('/tmp/other.html')), isEmpty);
    });
  }
  test(
      'only the current theme can read its own declared text fragments while starting and after activation',
      () async {
    final installed = await market.install(market.validatePackage(_zip()));
    final item =
        (await market.findInstalled(installed.id, prepareTheme: true))!;
    final theme = item.preparedTheme!;
    controller.pendingTheme = theme;
    final bridge = ThemeBridge(controller,
        isActive: () => true,
        openNative: (_) {},
        initializationOnly: true,
        initializationPackage: theme.package);
    Future<Map<String, Object?>> read(ThemeBridge target, String path) =>
        target.callAsync({
          'method': 'assets.readText',
          'params': {'path': path}
        });
    expect((await read(bridge, 'ui/view.html'))['result'], '<h1>首页</h1>');
    for (final path in [
      'theme.json',
      'plugin.json',
      'ui/index.htm',
      'ui/app.mjs',
      'ui/../ui/view.html',
      'UI/view.html',
      'file:///ui/view.html'
    ]) {
      expect((await read(bridge, path))['ok'], false, reason: path);
    }
    controller.pendingTheme = null;
    controller.activeExecutableTheme = theme;
    expect((await read(bridge, 'ui/state.json'))['ok'], false);
    final active =
        ThemeBridge(controller, isActive: () => true, openNative: (_) {});
    await File('${item.installDirectory}/ui/state.json')
        .writeAsString('tampered');
    expect((await read(active, 'ui/state.json'))['result'],
        _files['ui/state.json']);
    expect((await read(active, 'ui/title.txt'))['result'], '鲸鲸');
    controller.activeExecutableTheme = null;
    expect((await read(active, 'ui/title.txt'))['ok'], false);
  });

  test('standalone HTML is a wallpaper without SDK or sibling file access',
      () async {
    final html = utf8.encode('<html><head></head><body>海</body></html>');
    final data = await market.inspectLocalPackage(html,
        hostVersion: '4.10.0', fileName: '鲸鲸.HTM');
    final bundle = data.bundle!;
    final item = await market.install(bundle);
    expect(bundle.files.keys, ['background/index.html']);
    expect(bundle.theme!.name, '鲸鲸');
    expect(bundle.theme!.metadata['permissions'], isEmpty);
    await controller.applyThemePackage(item.id, bundle.entryBytes);
    final wallpaper = controller.activeExecutableTheme!;
    final page = utf8.decode(wallpaper.documents['background/index.html']!);
    expect(page, contains("connect-src 'none'"));
    expect(page, isNot(contains('window.whale')));
    expect(wallpaper.surfaces, isEmpty);
    final update = await market.inspectLocalPackage(utf8.encode('<p>另一版</p>'),
        hostVersion: '4.10.0', fileName: '鲸鲸.htm');
    expect(update.bundle!.manifest.id, item.id);
    expect(update.bundle!.packageSha256, isNot(bundle.packageSha256));
    expect(
        (await market.inspectLocalPackage(html,
                hostVersion: '4.10.0', fileName: '海.html'))
            .bundle!
            .manifest
            .id,
        isNot(item.id));
    expect(await market.listInstalled(), hasLength(1));
    await expectLater(
        market.inspectLocalPackage(Uint8List.fromList([0xff]),
            hostVersion: '4.10.0', fileName: 'bad.html'),
        throwsA(isA<PluginMarketException>()));
    await expectLater(
        market.inspectLocalPackage(Uint8List(2097153),
            hostVersion: '4.10.0', fileName: 'big.html'),
        throwsA(isA<PluginMarketException>()));
  });

  test('standalone JSON accepts tokens but never resolves neighboring files',
      () async {
    final json = {
      'schema': 1,
      'id': 'single-theme',
      'name': '配色',
      'colors': {'accent': '#234567'}
    };
    final data = await market.inspectLocalPackage(utf8.encode(jsonEncode(json)),
        hostVersion: '4.10.0', fileName: 'theme.json');
    expect(data.bundle!.manifest.id, 'single-theme');
    expect(data.bundle!.files, isEmpty);
    for (final value in [
      {
        ...json,
        'background': {'html': 'ui/other.html'}
      },
      {
        ...json,
        'ui': {
          'layout': 'full',
          'engine': 'html',
          'entry': 'index.html',
          'fallback': 'native'
        }
      },
      {
        ...json,
        'permissions': ['runtime.control']
      },
      {'key': 'not a theme'},
    ]) {
      await expectLater(
          market.inspectLocalPackage(utf8.encode(jsonEncode(value)),
              hostVersion: '4.10.0', fileName: 'theme.json'),
          throwsA(isA<PluginMarketException>()));
    }
  });

  test(
      'invalid modules, document aliases and data are rejected before installing',
      () {
    for (final bytes in [
      _zip(minVersion: '4.9.0'),
      _zip(engine: 'browser'),
      _zip(files: {..._files, 'ui/state.json': '{'}),
      _zip(files: {..._files, 'ui/aux.json': '{}'}),
      _zip(files: {..._files, 'ui/helper.dll': 'payload'}),
      _zip(files: {..._files, 'ui//dup.json': '{}'}),
      _zip(assets: _files.keys.toList()),
      _zip(assets: [..._files.keys.skip(1), 'theme.json']),
      _zip(assets: [..._files.keys.skip(1), 'plugin.json']),
      _zip(files: {..._files, 'ui/text.txt': 'a' * (256 * 1024 + 1)}),
    ]) {
      expect(() => market.validatePackage(bytes),
          throwsA(isA<PluginMarketException>()));
    }
  });
}
