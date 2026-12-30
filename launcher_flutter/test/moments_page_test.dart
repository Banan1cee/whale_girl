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
import 'package:whale_launcher/ui/pages/moments_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

void main() {
  testWidgets('moments restores auto policy and executes selected interaction',
      (tester) async {
    tester.view.physicalSize = const Size(1240, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final writes = <Map<String, dynamic>>[];
    final api = LauncherApi(client: MockClient((request) async {
      final key = '${request.method} ${request.url.path}';
      Map<String, dynamic> result;
      switch (key) {
        case 'GET /api/moments/publish-settings':
          result = {
            'ok': true,
            'settings': {
              'featureEnabled': false,
              'enabled': false,
              'withImage': true,
              'interval': 6,
              'maxPerDay': 1,
            }
          };
        case 'GET /api/moments/settings':
          result = {
            'ok': true,
            'autoLike': false,
            'autoReadEveryHours': 4,
            'autoLikeMaxPerDay': 3,
          };
        case 'GET /api/moments/latest':
          result = {
            'ok': true,
            'snapshot': {
              'items': [
                {'nickname': '缓存动态', 'text': '最近快照', 'time': '刚刚'}
              ]
            }
          };
        case 'POST /api/moments/publish-settings':
        case 'POST /api/moments/settings':
          writes.add({
            'path': request.url.path,
            'body': jsonDecode(request.body) as Map<String, dynamic>,
          });
          result = {'ok': true};
        case 'POST /api/moments/action':
          writes.add({
            'path': request.url.path,
            'body': jsonDecode(request.body) as Map<String, dynamic>,
          });
          result = {'ok': true, 'id': 'action-1'};
        case 'GET /api/moments/result':
          expect(request.url.queryParameters['id'], 'action-1');
          result = {'ok': true, 'status': 'done'};
        default:
          throw StateError('Unexpected request: $key');
      }
      return http.Response(
        jsonEncode(result),
        200,
        headers: const <String, String>{
          'content-type': 'application/json; charset=utf-8',
        },
      );
    }));
    final controller = LauncherAppController(
      platform: LauncherPlatform(Directory.systemTemp.path),
      api: api,
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(LauncherTheme(
      colors: LauncherColors.dark(),
      config: const LauncherUiConfig(),
      child: MaterialApp(
          home: Scaffold(body: MomentsPage(controller: controller))),
    ));
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 80));
    }
    await tester.pumpAndSettle();
    expect(find.text('缓存动态 · 刚刚'), findsOneWidget);
    final daily = find.byType(LauncherField).at(1);
    await tester.enterText(daily, '1.5');
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('每天最多应为'), findsWidgets);
    expect(writes, isEmpty);
    await tester.enterText(daily, '2');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(writes.last['body'], containsPair('maxPerDay', 2));
    final autoLike = find.ancestor(
      of: find.text('自动点赞（模型判断）'),
      matching: find.byType(LauncherCheckbox),
    );
    await tester.ensureVisible(autoLike);
    await tester.tap(autoLike);
    await tester.pumpAndSettle();
    expect(writes.last['body'], {
      'moments.autoLike': true,
      'moments.autoReadEveryHours': 4,
    });

    await tester.ensureVisible(find.text('手动互动'));
    await tester.tap(find.text('手动互动'));
    await tester.pumpAndSettle();
    final fields = find.byType(LauncherField);
    final manualPublisher = fields
        .evaluate()
        .map((element) => element.widget)
        .whereType<LauncherField>()
        .firstWhere((field) => field.label == '发布者准确昵称');
    final comment = fields
        .evaluate()
        .map((element) => element.widget)
        .whereType<LauncherField>()
        .firstWhere((field) => field.label == '评论内容 / 发布文案草稿');
    await tester.enterText(find.byWidget(manualPublisher), '主人');
    await tester.enterText(find.byWidget(comment), '测试互动');
    final keyword = find
        .byType(LauncherField)
        .evaluate()
        .map((e) => e.widget)
        .whereType<LauncherField>()
        .firstWhere((field) => field.label == '正文关键词（可留空）');
    await tester.enterText(find.byWidget(keyword), '关键词');
    await tester.drag(
      find.byType(SingleChildScrollView).first,
      const Offset(0, -500),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('执行所选互动'));
    await tester.tap(find.text('执行所选互动'));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    final action = writes.lastWhere(
      (item) => item['path'] == '/api/moments/action',
    );
    expect(action['body'], {
      'action': 'like',
      'publisher': '主人',
      'keyword': '关键词',
      'content': '测试互动',
      'replyTo': '',
    });
    expect(find.textContaining('互动已执行'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
