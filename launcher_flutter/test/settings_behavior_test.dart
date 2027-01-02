import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;
import 'package:flutter/services.dart' show rootBundle;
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

class _Settings {
  final writes = <Map<String, dynamic>>[];
  final memoryCalls = <String>[];
  String provider = 'visual';
  String keyMasked = '';
  bool failMemory = true, rejectSave = false;
  Completer<void>? save, reload;
  late final LauncherAppController controller;
  final key =
      find.byWidgetPredicate((w) => w is TextField && w.obscureText).first;
  List<Map<String, dynamic>> get requests => writes
      .where((w) => w['path'] == '/api/settings')
      .map((w) => w['body'] as Map<String, dynamic>)
      .toList();

  Future<void> show(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1240, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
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
          await reload?.future;
          result = {
            'ok': true,
            'provider': provider,
            'hasKey': keyMasked.isNotEmpty,
            'keyMasked': keyMasked,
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
                'group': '国内模型',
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
          await save?.future;
          if (rejectSave) {
            return http.Response('{"ok":false,"error":"busy"}', 409);
          }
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
        case 'POST /api/config/clear-secrets':
          writes.add(
              {'path': request.url.path, 'body': jsonDecode(request.body)});
          await save?.future;
          result = {'ok': true};
        case 'POST /api/config':
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expectSync(body.keys, ['patch']);
          expectSync(
              (body['patch'] as Map).keys.every((key) =>
                  '$key'.startsWith('deepseek.') ||
                  '$key'.startsWith('admin.') ||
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
    controller = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path), api: api);
    addTearDown(controller.dispose);
    await mount(tester);
  }

  Future<void> mount(WidgetTester tester) async {
    rootBundle.evict('assets/config/windows-settings.json');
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
  }
}

void main() {
  testWidgets('首次配置没有密钥时不显示已保存', (tester) async {
    await _Settings().show(tester);
    expect(find.text('尚未设置 API Key'), findsOneWidget);
    expect(find.textContaining('留空保留'), findsNothing);
  });

  testWidgets('已配置时提示保留原密钥，输入框不回填掩码', (tester) async {
    final page = _Settings()..keyMasked = 'de********mo';
    await page.show(tester);
    expect(find.text('已设置 de********mo，留空保留'), findsOneWidget);
    expect(tester.widget<TextField>(page.key).controller!.text, isEmpty);
  });

  testWidgets('温度越界时在输入框旁提示范围，自动保存不写入', (tester) async {
    final page = _Settings();
    await page.show(tester);
    final temperature = find.byWidgetPredicate(
        (widget) => widget is LauncherField && widget.label == '温度');
    await tester.ensureVisible(temperature);
    await tester.enterText(temperature, '2.5');
    await tester.pump();
    expect(find.textContaining('温度应为 0～2'), findsWidgets);
    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(page.writes, isEmpty);
  });

  for (final scenario in ['新输入', '恢复草稿', '保存失败']) {
    testWidgets('快速切换厂商时密钥仍归原厂商（$scenario）', (tester) async {
      final reject = scenario == '保存失败';
      final page = _Settings()..rejectSave = reject;
      await page.show(tester);
      if (scenario == '恢复草稿') {
        await tester.pumpWidget(const SizedBox.shrink());
        page.provider = 'tju'; // 旧配置需要迁移时也不能顺带提交草稿。
        page.controller.themeSettingsDrafts
            .update('launcher/settings/business/chat', {'apiKey': 'synthetic'});
        await page.mount(tester);
      } else {
        await tester.enterText(page.key, 'synthetic');
      }
      final combo = find.byType(LauncherCombo).first;
      await tester.tap(combo, kind: PointerDeviceKind.mouse);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(find.text('Text（text）').last);
      await tester.pumpAndSettle();
      expect(page.requests, isNotEmpty);
      expect(page.requests.first['provider'], 'visual');
      expect(page.requests.first['apiKey'], 'synthetic');
      if (reject) {
        expect(tester.widget<LauncherCombo>(combo).value, 'visual');
        expect(
            tester.widget<TextField>(page.key).controller!.text, 'synthetic');
        final admin =
            find.byWidgetPredicate((w) => w is TextField && w.obscureText).last;
        await tester.ensureVisible(admin);
        await tester.tap(admin);
        await tester.pumpAndSettle();
        expect(page.requests, hasLength(1), reason: '切换到其他表单不应重试');
        page.rejectSave = false;
        await tester.ensureVisible(find.text('重试保存'));
        await tester.tap(find.text('重试保存'));
        await tester.pumpAndSettle();
        expect(page.requests.last['provider'], 'visual');
      } else {
        expect(page.requests.last['provider'], 'text');
        expect(page.requests.last.containsKey('apiKey'), isFalse);
      }
      expect(page.requests, hasLength(2));
    });
  }

  testWidgets('清除魔咒取消旧口令，清除期间的输入留到下一次保存', (tester) async {
    final page = _Settings()..save = Completer<void>();
    await page.show(tester);
    final admin =
        find.byWidgetPredicate((w) => w is TextField && w.obscureText).last;
    await tester.ensureVisible(admin);
    await tester.enterText(admin, 'old');
    final clear = find.text('清除魔咒');
    await tester.ensureVisible(clear);
    await tester.tap(clear, kind: PointerDeviceKind.mouse);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(page.writes, hasLength(1));
    expect(page.writes.single['path'], '/api/config/clear-secrets');
    expect(tester.widget<TextField>(admin).controller!.text, isEmpty);
    await tester.enterText(admin, 'new');
    page.save!.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(admin).controller!.text, 'new');
    expect(await AutoSaveForm.flushAll(), isTrue);
    expect(page.writes, hasLength(2));
    expect(page.writes.last['body']['patch']['admin.spell'], 'new');
  });

  testWidgets('刷新前提交原值，刷新期间修改的密钥仍保留到下次提交', (tester) async {
    final page = _Settings();
    await page.show(tester);
    page.reload = Completer<void>();
    await tester.enterText(page.key, 'before');
    final refresh = find.byType(RefreshButton).last;
    await tester.ensureVisible(refresh);
    await tester.tap(refresh, kind: PointerDeviceKind.mouse);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(page.requests, hasLength(1));
    expect(page.requests.single['apiKey'], 'before');
    await tester.enterText(page.key, 'during');
    page.reload!.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(page.key).controller!.text, 'during');
    expect(await AutoSaveForm.flushAll(), isTrue);
    expect(page.requests.map((r) => r['apiKey']), ['before', 'during']);
  });

  for (final edit in [false, true]) {
    testWidgets('手动保存与失焦只写一次，聚焦时不清空密钥（重新输入=$edit）', (tester) async {
      final page = _Settings()..save = Completer<void>();
      await page.show(tester);
      await tester.enterText(page.key, 'synthetic');
      final button = find.text('保存 API 接入');
      await tester.ensureVisible(button);
      await tester.tap(button, kind: PointerDeviceKind.mouse);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(page.requests, hasLength(1));
      if (edit) {
        await tester.enterText(page.key, 'changed');
        await tester.enterText(page.key, 'synthetic');
      } else {
        await tester.ensureVisible(page.key);
        await tester.tap(page.key);
        await tester.pump();
      }
      page.save!.complete();
      await tester.pumpAndSettle();
      expect(
          page.writes.map((w) => w['path']), ['/api/settings', '/api/config']);
      expect(tester.widget<TextField>(page.key).controller!.text, 'synthetic');
      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.widget<TextField>(page.key).controller!.text, isEmpty);
      if (!edit) expect(page.requests, hasLength(1));
    });
  }

  testWidgets(
      'provider changes preserve masked credentials and legacy import needs confirmation',
      (tester) async {
    final page = _Settings();
    await page.show(tester);
    final writes = page.writes;
    final memoryCalls = page.memoryCalls;
    final controller = page.controller;
    final provider = find.byType(LauncherCombo).first;
    final dropdown = tester.widget<LauncherCombo>(provider);
    expect(dropdown.items.first, 'deepseek');
    expect(dropdown.itemLabels['deepseek'], '【国内模型】DeepSeek 官方（deepseek）');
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
    page.failMemory = false;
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
