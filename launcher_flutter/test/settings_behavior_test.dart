import 'dart:convert';
import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/pages/settings_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

void main() {
  testWidgets(
      'provider changes preserve masked credentials and legacy import needs confirmation',
      (tester) async {
    tester.view.physicalSize = const Size(1240, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final writes = <Map<String, dynamic>>[];
    final memoryCalls = <String>[];
    var failMemory = true;
    final api = LauncherApi(client: MockClient((request) async {
      final key = '${request.method} ${request.url.path}';
      Map<String, dynamic> result;
      switch (key) {
        case 'GET /api/memory/import/status':
          memoryCalls.add(key);
          result = {
            'ok': true,
            'pending': true,
            'plan': {'imported': 2, 'merged': 1, 'messages': 3, 'notes': 4}
          };
        case 'POST /api/memory/import':
          memoryCalls.add(key);
          expectSync(jsonDecode(request.body), <String, dynamic>{});
          if (failMemory) {
            return http.Response('{"ok":false,"error":"conversion busy"}', 409);
          }
          result = {
            'ok': true,
            'imported': 2,
            'merged': 1,
            'messages': 3,
            'notes': 4
          };
        case 'POST /api/memory/import/ack':
          memoryCalls.add(key);
          expectSync(jsonDecode(request.body), <String, dynamic>{});
          result = {'ok': true};
        case 'GET /api/config':
          result = {
            'ok': true,
            'config': {
              'deepseek': {
                'temperature': 0.95,
                'maxTokens': 700,
                'frequencyPenalty': 0,
                'presencePenalty': 0,
                'timeoutMs': 45000
              },
              'vision': {'timeoutMs': 30000},
              'group': {
                'requireAt': true,
                'freeChat': false,
                'freeChatChance': 0.1
              },
              'wechat': {
                'dbDir': '',
                'staleAfterSec': 300,
                'ignoreSenders': ['test-a', 'test-b'],
                'pipelineWorkers': 2,
                'pipelineQueueLimit': 16
              },
              'admin': {'minutes': 30}
            },
            'secrets': <String, dynamic>{}
          };
        case 'GET /api/settings':
          result = {
            'ok': true,
            'provider': 'visual',
            'baseUrl': 'https://visual.test/v1',
            'model': 'see',
            'vision': {
              'provider': '',
              'model': 'see',
              'baseUrl': 'https://visual.test/v1'
            },
            'providers': {
              'deepseek': {
                'label': 'DeepSeek 官方',
                'baseUrl': 'https://api.deepseek.com',
                'model': 'deepseek-flash',
                'models': ['deepseek-flash'],
                'visionModels': <String>[]
              },
              'tju': {
                'label': '天津大学',
                'baseUrl': 'https://ai.tju.edu.cn/api/v3',
                'model': 'tju-llm',
                'models': ['tju-llm'],
                'visionModels': <String>[]
              },
              'visual': {
                'label': 'Visual',
                'baseUrl': 'https://visual.test/v1',
                'model': 'see',
                'models': ['text', 'see'],
                'visionModels': ['see']
              },
              'text': {
                'label': 'Text',
                'baseUrl': 'https://text.test/v1',
                'model': 'chat',
                'models': ['chat', 'reason'],
                'visionModels': <String>[]
              },
            }
          };
        case 'POST /api/settings':
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expectSync(
              body.keys.toSet().difference({
                'provider',
                'baseUrl',
                'model',
                'thinking',
                'mock',
                'visionProvider',
                'visionModel',
                'visionBaseUrl',
                'apiKey'
              }),
              isEmpty);
          writes.add({'path': request.url.path, 'body': body});
          result = {'ok': true};
        case 'POST /api/config/reset':
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expectSync(body, {
            'paths': [
              'deepseek.temperature',
              'deepseek.maxTokens',
              'deepseek.frequencyPenalty',
              'deepseek.presencePenalty',
              'deepseek.timeoutMs'
            ]
          });
          writes.add({'path': request.url.path, 'body': body});
          result = {'ok': true, 'unknown': <String>[]};
        case 'POST /api/config':
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expectSync(body.keys, ['patch']);
          expectSync(
              (body['patch'] as Map).keys.every((key) =>
                  '$key'.startsWith('deepseek.') ||
                  key == 'vision.timeoutMs' ||
                  '$key'.startsWith('wechat.') ||
                  '$key'.startsWith('group.')),
              true);
          writes.add({'path': request.url.path, 'body': body});
          result = {'ok': true};
        default:
          throw StateError('Unexpected request: $key');
      }
      return http.Response(jsonEncode(result), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }));
    final controller = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path), api: api);
    addTearDown(controller.dispose);
    await tester.pumpWidget(LauncherTheme(
        colors: LauncherColors.dark(),
        config: const LauncherUiConfig(),
        child: MaterialApp(
            home: Scaffold(body: SettingsPage(controller: controller)))));
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    expect(writes, isEmpty, reason: 'programmatic loading must not save');
    final provider = find.byType(LauncherCombo).first;
    final dropdown = tester.widget<LauncherCombo>(provider);
    expect(dropdown.items.first, 'deepseek');
    expect(dropdown.items, isNot(contains('tju')));
    expect(dropdown.itemLabels.values, contains('Text（text）'));
    await tester.tap(provider);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Text（text）').last);
    await tester.pumpAndSettle();
    expect(
        writes.where((item) => item['path'] == '/api/settings'), hasLength(1));
    final body = writes.first['body'] as Map<String, dynamic>;
    expect(body['provider'], 'text');
    expect(body['baseUrl'], 'https://text.test/v1');
    expect(body['model'], 'chat');
    expect(body['visionProvider'], 'visual');
    expect(body['visionModel'], 'see');
    expect(body.containsKey('apiKey'), false,
        reason: 'empty masked key must preserve existing secret');
    final keyField = find
        .byWidgetPredicate(
            (widget) => widget is TextField && widget.obscureText)
        .first;
    await tester.ensureVisible(keyField);
    await tester.enterText(keyField, 'synthetic-');
    await tester.pump(const Duration(milliseconds: 500));
    expect(
        writes.where((item) => item['path'] == '/api/settings'), hasLength(1));
    expect(tester.widget<TextField>(keyField).controller!.text, 'synthetic-');
    await tester.enterText(keyField, 'synthetic-complete');
    await tester.pump(const Duration(milliseconds: 500));
    expect(
        writes.where((item) => item['path'] == '/api/settings'), hasLength(1));
    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(
        writes.where((item) => item['path'] == '/api/settings'), hasLength(2));
    final savedKey =
        writes.lastWhere((item) => item['path'] == '/api/settings');
    expect((savedKey['body'] as Map)['apiKey'], 'synthetic-complete');
    expect(tester.widget<TextField>(keyField).controller!.text, isEmpty);
    final schema = jsonDecode(
            File('assets/config/windows-settings.json').readAsStringSync())
        as Map<String, dynamic>;
    controller.snapshot =
        const LauncherRuntimeSnapshot(nodeUp: true, nodeReady: true);
    final runtimeTitle =
        '${(schema['groups'] as List).cast<Map<String, dynamic>>().firstWhere((g) => g['id'] == 'advanced.runtime')['title']}';
    await tester.ensureVisible(find.text(runtimeTitle));
    await tester.tap(find.text(runtimeTitle));
    await tester.pumpAndSettle();
    final importButton = find.text('重新检查并转换');
    await tester.ensureVisible(importButton);
    await tester.tap(importButton);
    await tester.pumpAndSettle();
    expect(find.text('转换旧版记忆'), findsOneWidget);
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(memoryCalls, ['GET /api/memory/import/status']);
    expect(find.text('已取消，什么都没改。'), findsOneWidget);
    await tester.ensureVisible(importButton);
    await tester.tap(importButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('开始转换'));
    await tester.pumpAndSettle();
    expect(memoryCalls.last, 'POST /api/memory/import');
    expect(memoryCalls.length, 3);
    expect(find.textContaining('旧版记忆操作失败'), findsOneWidget);
    expect(find.text('正在处理…'), findsNothing);
    failMemory = false;
    await tester.ensureVisible(importButton);
    await tester.tap(importButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('开始转换'));
    await tester.pumpAndSettle();
    expect(find.text('记忆已导入'), findsOneWidget);
    expect(memoryCalls.last, 'POST /api/memory/import',
        reason: 'do not acknowledge until result dialog is closed');
    await tester.tap(find.text('确定').last);
    await tester.pumpAndSettle();
    expect(memoryCalls.last, 'POST /api/memory/import/ack');
    expect(find.text('正在处理…'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
