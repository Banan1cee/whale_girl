import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/pages/plugins_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/plugin_market_layout.dart';
import 'support/market_fixtures.dart';

class PageMarket extends PluginMarketService {
  PageMarket(String root) : super(rootDirectory: root);
  final entries = [
    marketEntry('first', name: '自动消息整理'),
    marketEntry('second', name: '会话工具箱'),
    marketEntry('third', name: '这是用于测试超长标题也不会挤压官方与等级标识的插件'),
    marketEntry('future', name: '新版本功能', minimum: '99.0.0')
  ];
  Completer<List<PluginCatalogEntry>>? pending;
  int saves = 0;
  @override
  Future<List<PluginCatalogEntry>> catalog({bool force = false}) async =>
      pending == null ? entries : pending!.future;
  @override
  Future<List<PersonaCatalogEntry>> personaCatalog(
          {bool force = false}) async =>
      [];
  @override
  Future<List<PersonaCatalogEntry>> installedPersonas() async => [];
  @override
  Future<List<InstalledPlugin>> listInstalled() async =>
      [installedEntry(entries[0])];
  @override
  Future<Map<String, MarketFavorite>> favorites(Iterable<String> ids) async =>
      {for (final id in ids) id: const MarketFavorite(12, false)};
  @override
  Future<Map<int, int>> feedback() async => {12: 8};
  @override
  Future<Uint8List> fetchReadme(PluginCatalogEntry entry,
          {int limit = pluginSettingsLimit}) async =>
      Uint8List.fromList(utf8.encode(
          '# 使用说明\n\n本插件提供消息整理与查询功能。\n\n## 快速开始\n\n1. 安装插件\n2. 在设置中确认权限\n\n| 配置 | 默认 |\n| --- | --- |\n| 查询 | 关闭 |\n\n```json\n{"enabled": false}\n```'));
  @override
  Future<Map<String, dynamic>> readSettings(String id) async =>
      {'enabled': false};
  @override
  Future<void> saveSettings(String id, Map<String, dynamic> settings) async {
    saves++;
  }
}

void main() {
  late Directory root;
  late PageMarket market;
  late LauncherAppController controller;
  final screenshotKey = GlobalKey();
  setUp(() async {
    root = await Directory.systemTemp.createTemp('market-page-');
    await Directory('${root.path}/docs').create();
    await File('${root.path}/docs/插件免责声明.md').writeAsString('test disclaimer');
    market = PageMarket(root.path);
    controller = LauncherAppController(
        platform: LauncherPlatform(root.path),
        initialVersion: '4.4.0',
        pluginMarket: market,
        api: LauncherApi(
            client: MockClient((request) async => http.Response(
                jsonEncode(request.url.path == '/api/config'
                    ? {
                        'ok': true,
                        'config': {
                          'plugins': {
                            'disclaimer': {
                              'acknowledged': true,
                              'documentHash': sha256
                                  .convert(utf8.encode('test disclaimer'))
                                  .toString()
                            }
                          }
                        }
                      }
                    : {
                        'ok': true,
                        'features': [
                          {'key': 'plugins', 'value': true}
                        ]
                      }),
                200))));
  });
  tearDown(() async {
    controller.dispose();
    await root.delete(recursive: true);
  });

  Future<void> pumpPage(WidgetTester tester, Size size,
      {bool light = false}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    final colors = light ? LauncherColors.light() : LauncherColors.dark();
    await tester.pumpWidget(LauncherTheme(
        colors: colors,
        config: const LauncherUiConfig(),
        child: MaterialApp(
            theme: buildLauncherTheme(colors),
            home: Scaffold(
                body: RepaintBoundary(
                    key: screenshotKey,
                    child: ColoredBox(
                        color: colors.bg,
                        child: PluginsPage(controller: controller)))))));
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> capture(WidgetTester tester, String name) async {
    if (Platform.environment['MARKET_SCREENSHOTS'] != '1') return;
    await tester.pump();
    await tester.runAsync(() async {
      final boundary = screenshotKey.currentContext!.findRenderObject()
          as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        final output = Directory('../artifacts/market-parity');
        await output.create(recursive: true);
        await File('${output.path}/$name.png')
            .writeAsBytes(data!.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    });
  }

  setUpAll(() async {
    if (Platform.isWindows &&
        Platform.environment['MARKET_SCREENSHOTS'] == '1') {
      final font = FontLoader('Microsoft YaHei UI');
      font.addFont(File(r'C:\Windows\Fonts\msyh.ttc')
          .readAsBytes()
          .then((value) => ByteData.sublistView(value)));
      await font.load();
      for (final item in [
        ['Consolas', r'C:\Windows\Fonts\consola.ttf'],
        ['Segoe UI Symbol', r'C:\Windows\Fonts\seguisym.ttf'],
        [
          'MaterialIcons',
          r'D:\yg\knowcamp\tools\FVM\default\bin\cache\artifacts\material_fonts\MaterialIcons-Regular.otf'
        ],
      ]) {
        if (!await File(item[1]).exists()) continue;
        final loader = FontLoader(item[0])
          ..addFont(File(item[1])
              .readAsBytes()
              .then((value) => ByteData.sublistView(value)));
        await loader.load();
      }
    }
  });

  for (final width in [580.0, 960.0, 1240.0]) {
    testWidgets('market layout and actions at width $width', (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await pumpPage(tester, Size(width, 800));
      expect(find.byType(PluginMarketCard), findsNWidgets(4));
      expect(tester.takeException(), isNull);
      final cards = find.byType(PluginMarketCard);
      expect(tester.getSize(cards.first).height, 174);
      await capture(tester, 'discover-$width');
      await tester.tap(find.text('自动消息整理').first);
      await tester.pumpAndSettle();
      expect(find.text('← 返回插件市场'), findsOneWidget);
      expect(find.text('README'), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      expect(find.text('清单声明'), findsNothing);
      await capture(tester, 'detail-$width');
      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      expect(find.text('保存设置'), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      await capture(tester, 'settings-$width');
      await tester.tap(find.text('保存设置'));
      await tester.pumpAndSettle();
      expect(market.saves, 1);
      expect(find.text('README'), findsOneWidget);
      await tester.tap(find.text('← 返回插件市场'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('已安装').first);
      await tester.pumpAndSettle();
      expect(find.byType(PluginMarketCard), findsOneWidget);
      expect(find.text('设置'), findsNothing);
      await capture(tester, 'installed-$width');
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets(
      'local installed content is usable while remote catalog is pending',
      (tester) async {
    market.pending = Completer<List<PluginCatalogEntry>>();
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpPage(tester, const Size(960, 800));
    await tester.tap(find.text('已安装').first);
    await tester.pump();
    expect(find.byType(PluginMarketCard), findsOneWidget);
    await tester.tap(find.text('自动消息整理').first);
    await tester.pump();
    expect(find.text('← 返回插件市场'), findsOneWidget);
    market.pending!.complete(market.entries);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
  testWidgets('light theme preserves the same grid and metadata structure',
      (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpPage(tester, const Size(960, 800), light: true);
    expect(tester.takeException(), isNull);
    await capture(tester, 'discover-light');
  });
}
