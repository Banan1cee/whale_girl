import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/pages/stickers_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

void main() {
  Future<void> settleAsync(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets(
      'sticker page defaults to smart mode, searches meaning and saves new settings',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 1060);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final temp = Directory.systemTemp.createTempSync('sticker-page-test-');
    addTearDown(() => temp.delete(recursive: true));
    final image = File('${temp.path}/sticker.png');
    image.writeAsBytesSync(base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
      '/x8AAusB9Y9Z1N8AAAAASUVORK5CYII=',
    ));

    final configPatches = <Map<String, dynamic>>[];
    final meaningBodies = <Map<String, dynamic>>[];
    final api = LauncherApi(
      client: MockClient((request) async {
        if (request.method == 'GET' &&
            request.url.path == '/api/stickers/status') {
          return http.Response(
            jsonEncode(<String, dynamic>{
              'ok': true,
              'enabled': true,
              'fallback': false,
              'ensureSend': true,
              'demandChance': 0.4,
              'dir': temp.path,
              'emotions': <Map<String, dynamic>>[
                <String, dynamic>{
                  'key': 'dafeiyu',
                  'label': '大肥鱼',
                  'items': <Map<String, dynamic>>[
                    <String, dynamic>{
                      'id': 'dafeiyu/001.png',
                      'name': '001.png',
                      'path': image.path,
                      'hash': 'a' * 64,
                      'metadata': <String, dynamic>{
                        'summary': '挥拳冲破极限',
                        'meaning': '鼓励对方突破困难',
                        'visibleText': <String>['BREAK THROUGH'],
                        'emotion': <String>['热血'],
                        'intent': <String>['鼓励'],
                        'tone': <String>['鼓励', '强势'],
                        'action': <String>['挥拳'],
                        'useWhen': <String>['对方准备放弃时'],
                        'avoidWhen': <String>['严肃道歉场景'],
                        'keywords': <String>['别放弃'],
                        'intensity': 5,
                        'enabled': true,
                        'source': 'official',
                      },
                    },
                    <String, dynamic>{
                      'id': 'dafeiyu/002.png',
                      'name': '002.png',
                      'path': image.path,
                      'hash': 'b' * 64,
                      'metadata': <String, dynamic>{
                        'enabled': true,
                        'source': 'pending',
                      },
                    },
                  ],
                },
              ],
            }),
            200,
            headers: const <String, String>{
              'content-type': 'application/json; charset=utf-8',
            },
          );
        }
        if (request.method == 'POST' && request.url.path == '/api/config') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          configPatches.add(
            Map<String, dynamic>.from(body['patch'] as Map),
          );
          return http.Response('{"ok":true}', 200);
        }
        if (request.method == 'POST' &&
            request.url.path == '/api/stickers/meaning') {
          meaningBodies.add(
            jsonDecode(request.body) as Map<String, dynamic>,
          );
          return http.Response('{"ok":true,"metadata":{}}', 200);
        }
        return http.Response(
          '{"ok":false,"error":"unexpected ${request.method} ${request.url.path}"}',
          404,
        );
      }),
    );
    final controller = LauncherAppController(
      platform: LauncherPlatform(Directory.systemTemp.path),
      api: api,
    )..snapshot = const LauncherRuntimeSnapshot(nodeUp: true, nodeReady: true);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      LauncherTheme(
        colors: LauncherColors.dark(),
        config: const LauncherUiConfig(),
        child: MaterialApp(
          home: Scaffold(body: StickersPage(controller: controller)),
        ),
      ),
    );
    await settleAsync(tester);

    expect(find.text('智能选图'), findsOneWidget,
        reason: 'missing mode must use smart for old and new users');
    expect(find.text('2 张 · 1 有含义'), findsWidgets);

    final search = find.byWidgetPredicate(
      (widget) =>
          widget is TextField && widget.decoration?.hintText == '搜索含义、动作或图中文字',
    );
    await tester.enterText(search, '突破困难');
    await tester.pump();
    expect(find.text('挥拳冲破极限'), findsOneWidget);
    expect(find.text('001.png'), findsNothing);

    await tester.tap(find.byType(Switch).first);
    await settleAsync(tester);
    expect(meaningBodies, hasLength(1));
    expect(meaningBodies.single['hash'], 'a' * 64);
    expect(
      (meaningBodies.single['metadata'] as Map<String, dynamic>)['enabled'],
      false,
    );

    await tester.tap(find.byType(LauncherCombo).first);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('严格智能').last);
    await settleAsync(tester);

    expect(configPatches, hasLength(1));
    final patch = configPatches.single;
    expect(patch['features.stickers'], true);
    expect(patch['sticker.mode'], 'strict');
    expect(patch['sticker.fallback'], false);
    expect(patch['sticker.ensureSend'], true);
    expect(patch['sticker.demandChance'], 0.4);
  });

  testWidgets(
      'sticker page follows kernel status changes without stale online pill',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 1060);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final temp = Directory.systemTemp.createTempSync('sticker-page-status-');
    addTearDown(() => temp.delete(recursive: true));
    var kernelUp = true;
    var ready = true;
    var statusReads = 0;
    final api = LauncherApi(
      client: MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/api/status') {
          return http.Response(
            jsonEncode(<String, dynamic>{
              'ok': kernelUp,
              'nodeUp': kernelUp,
              'nodeReady': kernelUp && ready,
              'port': 8787,
              'pid': kernelUp ? 4321 : 0,
            }),
            200,
          );
        }
        if (request.method == 'GET' &&
            request.url.path == '/api/stickers/status' &&
            kernelUp) {
          statusReads++;
          return http.Response(
            jsonEncode(<String, dynamic>{
              'ok': true,
              'enabled': true,
              'fallback': false,
              'ensureSend': false,
              'demandChance': 0.7,
              'dir': temp.path,
              'emotions': <Map<String, dynamic>>[],
            }),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response(
          '{"ok":false,"error":"unexpected ${request.method} ${request.url.path}"}',
          kernelUp ? 404 : 503,
        );
      }),
    );
    final controller = LauncherAppController(
      platform: LauncherPlatform(temp.path),
      api: api,
    )..snapshot = const LauncherRuntimeSnapshot(nodeUp: true, nodeReady: true);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      LauncherTheme(
        colors: LauncherColors.dark(),
        config: const LauncherUiConfig(),
        child: MaterialApp(
          home: Scaffold(body: StickersPage(controller: controller)),
        ),
      ),
    );
    await settleAsync(tester);
    expect(find.text('内核在线'), findsOneWidget);

    kernelUp = false;
    await controller.refreshStatus();
    await tester.pump();
    expect(find.text('离线只读'), findsOneWidget);
    expect(find.textContaining('请先启动内核'), findsWidgets);

    kernelUp = true;
    ready = false;
    await controller.refreshStatus();
    await settleAsync(tester);
    expect(find.text('离线只读'), findsOneWidget);
    expect(statusReads, 1);

    ready = true;
    await controller.refreshStatus();
    await settleAsync(tester);
    expect(find.text('内核在线'), findsOneWidget);
    expect(statusReads, 2);
  });
}
