import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/pages/plugins_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';
import 'package:whale_launcher/ui/widgets/plugin_market_layout.dart';
import 'support/market_fixtures.dart';

const _pngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
    '/x8AAusB9Y9Z1N8AAAAASUVORK5CYII=';

String _sha(String character) => List<String>.filled(64, character).join();

class _StickerPageMarket extends PluginMarketService {
  _StickerPageMarket(String root, {this.entries = const <PluginCatalogEntry>[]})
      : super(rootDirectory: root);

  final List<PluginCatalogEntry> entries;

  @override
  Future<List<PluginCatalogEntry>> catalog({bool force = false}) async =>
      entries;

  @override
  Future<List<PersonaCatalogEntry>> personaCatalog(
          {bool force = false}) async =>
      const <PersonaCatalogEntry>[];

  @override
  Future<List<PersonaCatalogEntry>> installedPersonas() async =>
      const <PersonaCatalogEntry>[];

  @override
  Future<List<InstalledPlugin>> listInstalled() async =>
      const <InstalledPlugin>[];

  // 表情包用例不扫描旧插件，避免目录写入探测阻塞市场加载和临时目录清理。
  @override
  Future<List<LegacyInstalledPlugin>> listLegacyInstalled() async =>
      const <LegacyInstalledPlugin>[];

  @override
  List<String> residualPluginDataIds() => const <String>[];

  @override
  Future<Map<String, MarketFavorite>> favorites(Iterable<String> ids) async =>
      <String, MarketFavorite>{};

  @override
  Future<Map<int, int>> feedback() async => <int, int>{};
}

Map<String, dynamic> _manifest({
  String id = 'happy-pack',
  String name = '开心日常',
  String author = '鲸鲸作者',
  String version = '1.0.0',
  String category = '日常',
  String description = '适合聊天时表达开心与回应。',
  String license = '作者原创，允许个人使用。',
  int imageCount = 2,
}) =>
    <String, dynamic>{
      'format': 'whale-sticker-pack/1',
      'id': id,
      'name': name,
      'author': author,
      'version': version,
      'category': category,
      'description': description,
      'license': license,
      'imageCount': imageCount,
      'vectorVersion': 1,
      'dictionaryVersion': 1,
    };

Map<String, dynamic> _catalogItem({
  String id = 'happy-pack',
  String name = '开心日常',
  String author = '鲸鲸作者',
  String version = '1.0.0',
  int animatedCount = 1,
  bool withPreview = true,
}) =>
    <String, dynamic>{
      ..._manifest(
        id: id,
        name: name,
        author: author,
        version: version,
      ),
      'animatedCount': animatedCount,
      if (withPreview) 'preview': 'data:image/png;base64,$_pngBase64',
      'package': <String, dynamic>{
        'path': 'sticker-packs/$id-$version.zip',
        'bytes': 1024,
        'sha256': _sha('b'),
      },
    };

Map<String, dynamic> _installedItem({
  String id = 'happy-pack',
  String name = '开心日常',
  String author = '鲸鲸作者',
  String version = '1.0.0',
  bool enabled = false,
  bool damaged = false,
  int animatedCount = 1,
}) =>
    <String, dynamic>{
      ..._manifest(
        id: id,
        name: name,
        author: author,
        version: version,
      ),
      'enabled': enabled,
      'animatedCount': animatedCount,
      'damaged': damaged,
    };

http.Response _json(Map<String, dynamic> body, {int status = 200}) =>
    http.Response(
      jsonEncode(body),
      status,
      headers: const <String, String>{
        'content-type': 'application/json; charset=utf-8',
      },
    );

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 30));
  }
}

void main() {
  late Directory root;
  late String disclaimerHash;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('market-sticker-page-');
    await Directory('${root.path}/docs').create(recursive: true);
    const disclaimer = 'sticker disclaimer';
    await File('${root.path}/docs/插件免责声明.md').writeAsString(disclaimer);
    disclaimerHash = sha256.convert(utf8.encode(disclaimer)).toString();
  });

  tearDown(() async {
    await root.delete(recursive: true);
  });

  Future<LauncherAppController> pumpPage(
    WidgetTester tester, {
    required bool stickersEnabled,
    required Future<http.Response> Function(http.Request request) onRequest,
    List<PluginCatalogEntry> plugins = const <PluginCatalogEntry>[],
    Size size = const Size(1040, 920),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var configRead = false;
    final api = LauncherApi(
      client: MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/api/config') {
          configRead = true;
          return _json(<String, dynamic>{
            'ok': true,
            'config': <String, dynamic>{
              'plugins': <String, dynamic>{
                'disclaimer': <String, dynamic>{
                  'acknowledged': true,
                  'documentHash': disclaimerHash,
                },
              },
            },
          });
        }
        if (request.method == 'GET' && request.url.path == '/api/features') {
          return _json(<String, dynamic>{
            'ok': true,
            'features': <Map<String, dynamic>>[
              <String, dynamic>{'key': 'plugins', 'value': true},
              <String, dynamic>{
                'key': 'stickers',
                'value': stickersEnabled,
              },
            ],
          });
        }
        return onRequest(request);
      }),
    );
    final controller = LauncherAppController(
      platform: LauncherPlatform(root.path),
      initialVersion: '4.5.2',
      pluginMarket: _StickerPageMarket(root.path, entries: plugins),
      api: api,
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      LauncherTheme(
        colors: LauncherColors.dark(),
        config: const LauncherUiConfig(),
        child: MaterialApp(
          home: Scaffold(body: PluginsPage(controller: controller)),
        ),
      ),
    );
    // 等待真实免责声明文件读取完成，再进入表情包分类。
    for (var i = 0; i < 20 && !configRead; i++) {
      await _settle(tester);
    }
    expect(configRead, isTrue, reason: '市场未完成免责声明读取');
    await tester.pumpAndSettle();
    return controller;
  }

  testWidgets(
      'sticker packs stay off the plugin catalog path and errors stay in their category',
      (tester) async {
    final packCalls = <String>[];
    await pumpPage(
      tester,
      stickersEnabled: true,
      plugins: <PluginCatalogEntry>[
        marketEntry('regular-plugin', name: '普通插件'),
      ],
      onRequest: (request) async {
        if (request.url.path.startsWith('/api/stickers/packs/')) {
          packCalls.add(request.url.path);
          throw http.ClientException('offline');
        }
        return _json(<String, dynamic>{'ok': false, 'error': 'unexpected'},
            status: 404);
      },
    );

    expect(find.text('普通插件'), findsOneWidget);
    expect(packCalls, isEmpty);
    expect(find.textContaining('表情包目录'), findsNothing);

    await tester.tap(find.text('表情包'));
    await _settle(tester);
    expect(packCalls, <String>[
      '/api/stickers/packs/catalog',
      '/api/stickers/packs/list',
    ]);
    expect(find.textContaining('内核没在运行'), findsOneWidget);

    await tester.tap(find.text('概览'));
    await tester.pump();
    expect(find.text('普通插件'), findsOneWidget);
    expect(find.textContaining('表情包目录'), findsNothing);
    expect(find.textContaining('内核没在运行'), findsNothing);
    expect(packCalls, hasLength(2));
  });

  testWidgets('disabled sticker switch skips network and keeps plugins working',
      (tester) async {
    final packCalls = <String>[];
    await pumpPage(
      tester,
      stickersEnabled: false,
      plugins: <PluginCatalogEntry>[
        marketEntry('regular-plugin', name: '普通插件'),
      ],
      onRequest: (request) async {
        if (request.url.path.startsWith('/api/stickers/packs/')) {
          packCalls.add(request.url.path);
        }
        return _json(<String, dynamic>{'ok': true, 'items': <Object>[]});
      },
    );

    await tester.tap(find.text('表情包'));
    await _settle(tester);
    expect(packCalls, isEmpty);
    expect(find.textContaining('表情包总开关尚未开启'), findsOneWidget);

    await tester.tap(find.text('概览'));
    await tester.pump();
    expect(find.text('普通插件'), findsOneWidget);
    expect(find.textContaining('表情包总开关尚未开启'), findsNothing);
  });

  testWidgets(
      'preview shows metadata, passes sha256 on install, and handles lifecycle and errors',
      (tester) async {
    var installed = false;
    var enabled = false;
    var failInstall = true;
    final installBodies = <Map<String, dynamic>>[];
    final enableBodies = <Map<String, dynamic>>[];
    var rebuilds = 0;
    var uninstallCalls = 0;
    final sha = _sha('a');
    final catalog = _catalogItem(animatedCount: 1, withPreview: true);

    await pumpPage(
      tester,
      stickersEnabled: true,
      onRequest: (request) async {
        if (request.method != 'POST' ||
            !request.url.path.startsWith('/api/stickers/packs/')) {
          return _json(<String, dynamic>{'ok': false, 'error': 'unexpected'},
              status: 404);
        }
        final action = request.url.path.split('/').last;
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        switch (action) {
          case 'catalog':
            return _json(<String, dynamic>{
              'ok': true,
              'items': <Map<String, dynamic>>[catalog],
            });
          case 'list':
            return _json(<String, dynamic>{
              'ok': true,
              'items': installed
                  ? <Map<String, dynamic>>[
                      _installedItem(enabled: enabled),
                    ]
                  : <Map<String, dynamic>>[],
            });
          case 'preview':
            expect(body, <String, dynamic>{
              'id': 'happy-pack',
              'version': '1.0.0',
            });
            return _json(<String, dynamic>{
              'ok': true,
              'manifest': _manifest(),
              'images': <Map<String, dynamic>>[
                <String, dynamic>{
                  'data': _pngBase64,
                  'mime': 'image/png',
                  'summary': '开心挥手',
                  'meaning': '表示友好问候',
                },
              ],
              'rebuilt': 1,
              'sha256': sha,
            });
          case 'install':
            installBodies.add(body);
            if (failInstall) {
              return _json(<String, dynamic>{
                'ok': false,
                'error': '包摘要已经变化',
              }, status: 409);
            }
            installed = true;
            enabled = false;
            return _json(<String, dynamic>{
              'ok': true,
              'manifest': _manifest(),
              'rebuilt': 2,
            });
          case 'enable':
            enableBodies.add(body);
            enabled = body['enabled'] == true;
            return _json(<String, dynamic>{'ok': true});
          case 'rebuild':
            rebuilds++;
            return _json(<String, dynamic>{'ok': true, 'rebuilt': 2});
          case 'uninstall':
            uninstallCalls++;
            installed = false;
            enabled = false;
            return _json(<String, dynamic>{'ok': true});
          default:
            return _json(
              <String, dynamic>{'ok': false, 'error': 'unknown action'},
              status: 404,
            );
        }
      },
    );

    await tester.tap(find.text('表情包'));
    await _settle(tester);
    expect(find.byType(PluginMarketCard), findsOneWidget);
    expect(find.text('开心日常'), findsOneWidget);
    expect(find.text('动态表情包'), findsOneWidget);

    await tester.tap(find.text('开心日常'));
    await _settle(tester);
    expect(find.text('开心挥手'), findsOneWidget);
    expect(find.text('表示友好问候'), findsOneWidget);
    expect(find.textContaining('版本：v1.0.0'), findsOneWidget);
    expect(find.textContaining('作者：鲸鲸作者'), findsOneWidget);
    expect(find.textContaining('许可：作者原创'), findsOneWidget);
    expect(find.textContaining('校验摘要：aaaaaaaaaaaa'), findsOneWidget);

    await tester.tap(find.text('安装'));
    await tester.pumpAndSettle();
    expect(find.text('下载并安装'), findsOneWidget);
    await tester.tap(find.text('下载并安装'));
    await _settle(tester);

    expect(find.text('安装表情包失败'), findsOneWidget);
    expect(find.textContaining('包摘要已经变化'), findsWidgets);
    expect(installBodies, hasLength(1));
    expect(installBodies.single, <String, dynamic>{
      'id': 'happy-pack',
      'version': '1.0.0',
      'confirm': true,
      'sha256': sha,
    });
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();

    failInstall = false;
    await tester.tap(find.text('安装'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下载并安装'));
    await _settle(tester);
    expect(installBodies, hasLength(2));
    expect(installBodies.last['sha256'], sha);
    expect(find.textContaining('当前版本：v1.0.0'), findsOneWidget);
    expect(find.text('启用'), findsOneWidget);
    expect(find.text('重建向量'), findsOneWidget);
    expect(find.text('卸载'), findsOneWidget);

    await tester.tap(find.text('启用'));
    await _settle(tester);
    expect(enableBodies.last, <String, dynamic>{
      'id': 'happy-pack',
      'enabled': true,
    });
    expect(find.text('停用'), findsOneWidget);
    expect(find.textContaining('状态：已启用'), findsOneWidget);

    await tester.tap(find.text('重建向量'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('开始重建'));
    await _settle(tester);
    expect(rebuilds, 1);

    await tester.tap(find.text('停用'));
    await _settle(tester);
    expect(enableBodies.last, <String, dynamic>{
      'id': 'happy-pack',
      'enabled': false,
    });
    expect(find.text('启用'), findsOneWidget);

    await tester.tap(find.text('卸载'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(LauncherButton, '卸载').last,
    );
    await _settle(tester);
    expect(uninstallCalls, 1);
    expect(find.text('← 返回插件市场'), findsNothing);
    expect(find.text('安装'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'catalog newer version updates and exact author match is required',
      (tester) async {
    var installedVersion = '1.0.0';
    final installBodies = <Map<String, dynamic>>[];
    final catalog = _catalogItem(version: '2.0.0', withPreview: false);
    final mismatchCatalog = _catalogItem(
      id: 'author-pack',
      name: '作者校验',
      author: 'author',
      version: '2.0.0',
      withPreview: false,
    );

    await pumpPage(
      tester,
      stickersEnabled: true,
      onRequest: (request) async {
        final action = request.url.path.split('/').last;
        final body = request.body.isEmpty
            ? <String, dynamic>{}
            : jsonDecode(request.body) as Map<String, dynamic>;
        switch (action) {
          case 'catalog':
            return _json(<String, dynamic>{
              'ok': true,
              'items': <Map<String, dynamic>>[catalog, mismatchCatalog],
            });
          case 'list':
            return _json(<String, dynamic>{
              'ok': true,
              'items': <Map<String, dynamic>>[
                _installedItem(version: installedVersion),
                _installedItem(
                  id: 'author-pack',
                  name: '作者校验',
                  author: 'author ',
                  version: '1.0.0',
                ),
              ],
            });
          case 'preview':
            final version = body['version'] == '2.0.0' ? '2.0.0' : '1.0.0';
            return _json(<String, dynamic>{
              'ok': true,
              'manifest': body['id'] == 'author-pack'
                  ? _manifest(
                      id: 'author-pack',
                      name: '作者校验',
                      author: 'author',
                      version: version,
                    )
                  : _manifest(version: version),
              'images': <Map<String, dynamic>>[
                <String, dynamic>{
                  'data': _pngBase64,
                  'mime': 'image/png',
                  'summary': '更新预览',
                  'meaning': '',
                },
              ],
              'rebuilt': 0,
              'sha256': _sha('c'),
            });
          case 'install':
            installBodies.add(body);
            installedVersion = '${body['version']}';
            return _json(<String, dynamic>{
              'ok': true,
              'manifest': _manifest(version: installedVersion),
              'rebuilt': 0,
            });
          default:
            return _json(<String, dynamic>{'ok': true});
        }
      },
    );

    await tester.tap(find.text('表情包'));
    await _settle(tester);
    expect(find.text('更新'), findsOneWidget);
    expect(find.text('作者不一致，请先卸载'), findsOneWidget);

    await tester.tap(find.text('作者校验'));
    await _settle(tester);
    expect(find.text('更新'), findsNothing);
    expect(find.textContaining('作者信息与已安装版本不完全一致'), findsOneWidget);
    expect(find.text('卸载'), findsOneWidget);
    await tester.tap(find.text('← 返回插件市场'));
    await tester.pump();

    await tester.tap(find.text('开心日常'));
    await _settle(tester);
    expect(find.textContaining('版本：v2.0.0'), findsOneWidget);
    await tester.tap(find.text('更新'));
    await tester.pumpAndSettle();
    expect(find.text('下载并更新'), findsOneWidget);
    await tester.tap(find.text('下载并更新'));
    await _settle(tester);

    expect(installBodies, hasLength(1));
    expect(installBodies.single, <String, dynamic>{
      'id': 'happy-pack',
      'version': '2.0.0',
      'confirm': true,
      'sha256': _sha('c'),
    });
    expect(find.textContaining('当前版本：v2.0.0'), findsOneWidget);
    expect(find.text('更新'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('sticker catalog and preview fit compact and wide layouts',
      (tester) async {
    final catalog = _catalogItem(version: '1.0.0');
    for (final size in const <Size>[Size(580, 800), Size(1180, 900)]) {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await pumpPage(
        tester,
        stickersEnabled: true,
        size: size,
        onRequest: (request) async {
          final action = request.url.path.split('/').last;
          if (action == 'catalog') {
            return _json(<String, dynamic>{
              'ok': true,
              'items': <Map<String, dynamic>>[catalog],
            });
          }
          if (action == 'list') {
            return _json(<String, dynamic>{
              'ok': true,
              'items': <Map<String, dynamic>>[],
            });
          }
          if (action == 'preview') {
            return _json(<String, dynamic>{
              'ok': true,
              'manifest': _manifest(),
              'images': <Map<String, dynamic>>[
                <String, dynamic>{
                  'data': _pngBase64,
                  'mime': 'image/png',
                  'summary': '一张用于检查窄屏与宽屏排版的预览图',
                  'meaning': '确认图片和文字不会溢出卡片边界',
                },
              ],
              'rebuilt': 0,
              'sha256': _sha('d'),
            });
          }
          return _json(<String, dynamic>{'ok': true});
        },
      );
      await tester.tap(find.text('表情包'));
      await _settle(tester);
      expect(tester.getSize(find.byType(PluginMarketCard)).height, 174);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('开心日常'));
      await _settle(tester);
      expect(find.textContaining('一张用于检查窄屏与宽屏排版的预览图'), findsOneWidget);
      expect(find.textContaining('确认图片和文字不会溢出卡片边界'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('damaged sticker pack only exposes uninstall', (tester) async {
    var installed = true;
    final catalog = _catalogItem(version: '2.0.0', withPreview: false);

    await pumpPage(
      tester,
      stickersEnabled: true,
      onRequest: (request) async {
        final action = request.url.path.split('/').last;
        switch (action) {
          case 'catalog':
            return _json(<String, dynamic>{
              'ok': true,
              'items': <Map<String, dynamic>>[catalog],
            });
          case 'list':
            return _json(<String, dynamic>{
              'ok': true,
              'items': installed
                  ? <Map<String, dynamic>>[
                      _installedItem(
                        version: '1.0.0',
                        enabled: true,
                        damaged: true,
                      ),
                    ]
                  : <Map<String, dynamic>>[],
            });
          case 'preview':
            return _json(<String, dynamic>{
              'ok': true,
              'manifest': _manifest(version: '2.0.0'),
              'images': <Map<String, dynamic>>[],
              'rebuilt': 0,
            });
          case 'uninstall':
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            expect(body['confirm'], true);
            installed = false;
            return _json(<String, dynamic>{'ok': true});
          default:
            return _json(<String, dynamic>{'ok': true});
        }
      },
    );

    await tester.tap(find.text('表情包'));
    await _settle(tester);
    expect(find.text('卸载'), findsOneWidget);
    expect(find.text('更新'), findsNothing);

    await tester.tap(find.text('开心日常'));
    await _settle(tester);
    expect(find.text('卸载'), findsOneWidget);
    expect(find.text('更新'), findsNothing);
    expect(find.text('启用'), findsNothing);
    expect(find.text('停用'), findsNothing);
    expect(find.text('重建向量'), findsNothing);
    expect(find.textContaining('只能卸载'), findsOneWidget);

    await tester.tap(find.text('卸载'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(LauncherButton, '卸载').last);
    await _settle(tester);
    expect(installed, isFalse);
    expect(find.text('← 返回插件市场'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
