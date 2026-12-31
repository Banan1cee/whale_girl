import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whale_launcher/ui/widgets/launcher_startup.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/app/theme/theme_startup_guard.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/data/theme/launcher_executable_theme.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/pages/themes_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';

import 'support/theme_zip.dart';

class _Windows extends LauncherPlatform {
  _Windows(super.path);
  @override
  bool get isWindows => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late LauncherAppController host;
  late LauncherThemeStore store;

  LauncherAppController createHost() {
    final platform = _Windows(root.path);
    final controller = LauncherAppController(
        platform: platform,
        initialVersion: '4.10.0',
        themeStartupGuard: ThemeStartupGuard(platform.dataDirectory));
    addTearDown(controller.dispose);
    return controller;
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('whale-builtin-');
    addTearDown(() => root.deleteSync(recursive: true));
    host = createHost();
    store = LauncherThemeStore(host.platform.dataDirectory);
  });

  test('startup partial installs independently and fails closed after removal',
      () async {
    final service = host.pluginMarket;
    final archive = Archive();
    for (final name in ['plugin.json', 'theme.json', 'ui/index.html', 'ui/orbit.mp4', 'ui/orbit.gif']) {
      archive.addFile(ArchiveFile.bytes(
          name, File('examples/html-startup-theme/$name').readAsBytesSync()));
    }
    final pack = service.validatePackage(ZipEncoder().encodeBytes(archive));
    expect(pack.theme?.isStartupPage, true);
    final item = await service.install(pack, hostVersion: host.version);
    expect(await host.loadStartupPage(), isNull);
    await host.selectStartupPage(item);
    expect(host.usesStartup(item), true);
    expect(host.activeTheme, isNull);
    expect(store.loadSelection(), isNull);
    final next = createHost();
    final page = await next.loadStartupPage();
    expect(page?.surfaces.single.pages, {'startup'});
    expect(page?.resources['ui/orbit.mp4'],isNotEmpty);
    expect(page?.resources['ui/orbit.gif'],isNotEmpty);
    expect(page?.fullSurface, isNull);
    await host.selectStartupPage(null);
    expect(await next.loadStartupPage(), isNull);
    await host.selectStartupPage(item);
    await service.uninstall(item.id, expectedSha256: pack.packageSha256);
    expect(await next.loadStartupPage(), isNull);
  });

  testWidgets(
      'startup covers initialization and leaves after render, no fixed delay',
      (tester) async {
    final ready = Completer<void>();
    await tester.pumpWidget(LauncherStartup(
        initialize: () => ready.future,
        loadPage: () async => null,
        activeTheme: () => null,
        child: const SizedBox(key: ValueKey('workbench'))));
    expect(find.text('正在准备工作台'), findsOneWidget);
    expect(find.byKey(const ValueKey('workbench')), findsNothing);
    ready.complete();
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('workbench')), findsOneWidget);
    expect(find.text('正在准备工作台'), findsNothing);
  });

  Future<LauncherExecutableTheme> stage({bool reject = false}) async {
    void onChange() {
      final candidate = host.pendingTheme;
      if (candidate == null) return;
      expect(store.loadSelection(), isNull);
      expect(host.activeTheme, isNull);
      expect(host.themeStartupGuard!.needsRecovery, isTrue);
      if (reject) {
        host.rejectPendingTheme(candidate);
      } else {
        host.confirmPendingTheme(candidate);
      }
    }

    host.addListener(onChange);
    try {
      await host.applyBundledTheme('whalehaus');
      return host.activeExecutableTheme!;
    } finally {
      host.removeListener(onChange);
    }
  }

  test(
      'built-in assets work offline and persist only after the ready handshake',
      () async {
    final executable = await stage();
    expect(executable.package.isBundled, isTrue);
    expect(executable.package.name, '鲸鲸 · 玻璃构成');
    expect(executable.documents['ui/index.html'], isNotEmpty);
    expect(executable.sources['ui/app.js'], isNotEmpty);
    expect(executable.resources['ui/liquid-glass.js'], isNotEmpty);
    expect(executable.resources['ui/jingjing.png'], isNotEmpty);
    expect(executable.installDirectory, isEmpty);
    expect(host.activeThemePluginId, isEmpty);
    expect(host.themeStartupGuard!.needsRecovery, isFalse);
    expect(store.loadSelection()!.package.isBundled, isTrue);
    expect(await host.pluginMarket.listInstalled(), isEmpty);
    expect(
        root.listSync(recursive: true).whereType<File>().any((file) =>
            file.path.endsWith('theme.json') &&
            !file.path.endsWith('launcher-theme.json')),
        isFalse);

    final restored = createHost();
    await restored.restoreThemeSelection();
    expect(restored.activeTheme!.isBundled, isTrue);
    expect(restored.activeExecutableTheme!.documents, isNotEmpty);
    expect(restored.activeThemePluginId, isEmpty);
    final safe = createHost();
    await safe.restoreThemeSelection(skipThirdPartyThemes: true);
    expect(safe.activeTheme, isNull);
    expect(safe.activeExecutableTheme, isNull);
    await restored.clearThemePackage();
    expect(store.loadSelection(), isNull);
    expect(restored.themeStartupGuard!.needsRecovery, isFalse);
  });

  test('failed preload and unknown resource identifiers keep native appearance',
      () async {
    await expectLater(
        stage(reject: true), throwsA(isA<LauncherThemeException>()));
    expect(host.pendingTheme, isNull);
    expect(host.activeTheme, isNull);
    expect(store.loadSelection(), isNull);
    for (final id in ['../whalehaus', 'absent']) {
      await expectLater(
          host.applyBundledTheme(id), throwsA(isA<LauncherThemeException>()));
    }
  });

  test(
      'market and bundled themes with the same ID cannot impersonate each other',
      () async {
    final theme = (await stage()).package;
    final downloaded = LauncherThemePackage.parse(
        utf8.encode(jsonEncode(theme.toJson())),
        allowExecutable: true);
    expect(downloaded.isBundled, isFalse);
    expect(downloaded.storageId, 'whalehaus');
    expect(downloaded.storageId, isNot(theme.storageId));
    await host.storageForTheme(theme.storageId).set('night', true);
    expect(
        await host.storageForTheme(downloaded.storageId).get('night'), isNull);
    await store.save(downloaded, pluginId: downloaded.id);
    final other = createHost();
    await other.restoreThemeSelection();
    expect(other.activeTheme, isNull, reason: 'no installed package');
    final file = File(store.path);
    final raw = jsonDecode(file.readAsStringSync()) as Map;
    raw['bundledId'] = downloaded.id;
    file.writeAsStringSync(jsonEncode(raw));
    expect(store.loadSelection(), isNull, reason: 'ambiguous source');
  });

  test(
      'file changes for a namesake do not cancel the bundled WebView or its settings',
      () async {
    final service = host.pluginMarket;
    final copy = service.validatePackage(
        themeZip('2.0.2', id: 'whalehaus', name: 'Downloaded'));
    final staged = Completer<LauncherExecutableTheme>();
    host.addListener(() {
      final theme = host.pendingTheme;
      if (theme != null && !staged.isCompleted) staged.complete(theme);
    });
    final switching = host.applyBundledTheme('whalehaus');
    final pending = await staged.future;
    final installed = await service.install(copy, hostVersion: host.version);
    expect(host.pendingTheme, same(pending));
    expect(host.themeFileInUse(installed.id), isFalse);
    await host.confirmPendingTheme(pending);
    await switching;
    expect(host.isCurrentTheme(installed), isFalse);
    await host.storageForTheme(pending.package.storageId).set('night', true);
    await service.uninstall(installed.id, expectedSha256: copy.packageSha256);
    expect(host.activeExecutableTheme, same(pending));
    expect(host.activeTheme!.isBundled, isTrue);
    expect(await host.storageForTheme(pending.package.storageId).get('night'),
        isTrue);
    expect(store.loadSelection()!.package.isBundled, isTrue);
    await host.clearThemePackage();
    expect(await host.storageForTheme(pending.package.storageId).get('night'),
        isTrue);
  });

  test(
      'a later request can cancel asset loading without leaving a pending theme',
      () async {
    final opening = host.applyBundledTheme('whalehaus');
    final cancelled =
        expectLater(opening, throwsA(isA<LauncherThemeException>()));
    await host.clearThemePackage();
    await cancelled;
    expect(host.pendingTheme, isNull);
    expect(store.loadSelection(), isNull);
  });

  testWidgets('native appearance offers the bundled switch without downloads',
      (tester) async {
    host.selectPage(LauncherPage.themes);
    await tester.runAsync(() => host.bundledThemes.entries);
    await tester.binding.setSurfaceSize(const Size(830, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      home: LauncherTheme(
        colors: LauncherColors.light(),
        config: const LauncherUiConfig(),
        child: Scaffold(
            body: ThemesPage(
          controller: host,
          loadInstalledThemes: () async => const [],
        )),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('切换主题'), findsOneWidget);
    expect(find.text('鲸鲸 · 玻璃构成'), findsOneWidget);
    expect(find.text('自定义内置外观'), findsOneWidget);
    expect(
        find.byKey(const ValueKey('theme:bundled_whalehaus')), findsOneWidget);
    expect(find.text('正在使用'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.binding.setSurfaceSize(const Size(360, 710));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('theme:bundled_whalehaus')).hitTestable(),
        findsOneWidget);
    expect(find.text('鲸鲸原生外观'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
