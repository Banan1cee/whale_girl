import 'dart:async';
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

typedef _Json = Map<String, dynamic>;

_Json _image(String name, String hash,
        {String source = 'pending', bool enabled = true}) =>
    {
      'id': '开心/$name.png',
      'name': '$name.png',
      'hash': hash * 64,
      'metadata': {
        'source': source,
        'enabled': enabled,
        if (source != 'pending') ...{
          'summary': '海豹拍手',
          'meaning': '夸奖你',
          'visibleText': ['真棒'],
          'keywords': ['考试成功'],
        },
      },
    };

class _Library {
  final items = [
    _image('first', 'a', enabled: false),
    _image('duplicate', 'a', enabled: false),
    _image('second', 'b'),
    _image('saved', 'c', source: 'manual'),
  ];
  final calls = <(String, _Json)>[];
  Future<_Json> Function(String, _Json)? handle;
  _Json get status => {
        'ok': true,
        'enabled': true,
        'mode': 'smart',
        'fallback': true,
        'ensureSend': true,
        'dir': 'data/stickers',
        'emotions': [
          {
            'key': 'happy',
            'label': '开心',
            'count': items.length,
            'items': items
          },
          {'key': 'angry', 'label': '炸毛', 'count': 0, 'items': <_Json>[]},
        ],
      };

  Future<LauncherAppController> mount(WidgetTester tester,
      {bool online = true, double width = 1440}) async {
    tester.view.physicalSize = Size(width, 1060);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = LauncherApi(client: MockClient((request) async {
      final path = request.url.path;
      final body = request.body.isEmpty
          ? <String, dynamic>{}
          : jsonDecode(request.body) as _Json;
      calls.add((path, body));
      final response = switch (path) {
        '/api/stickers/status' => status,
        '/api/config' => <String, dynamic>{'ok': true},
        _ => await handle!(path, body),
      };
      return http.Response(jsonEncode(response), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }));
    final controller = LauncherAppController(
        platform: LauncherPlatform(Directory.systemTemp.path), api: api)
      ..snapshot = LauncherRuntimeSnapshot(nodeUp: online, nodeReady: online);
    addTearDown(controller.dispose);
    await tester.pumpWidget(LauncherTheme(
        colors: LauncherColors.dark(),
        config: const LauncherUiConfig(),
        child: MaterialApp(
            home: Scaffold(body: StickersPage(controller: controller)))));
    await tester.pumpAndSettle();
    calls.clear();
    return controller;
  }
}

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label).last;
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
      'local match sends only the input text to match and renders the reasons',
      (tester) async {
    final library = _Library();
    library.handle = (path, body) async => {
          'ok': true,
          'items': [
            {
              ...library.items.last,
              'emotion': 'happy',
              'score': 0.91,
              'reasons': ['命中关键词'],
            }
          ],
        };
    await library.mount(tester);
    await _tap(tester, '本地匹配测试');
    await tester.enterText(
        find.descendant(
            of: find.byType(LauncherDialog), matching: find.byType(TextField)),
        '  考试成功  ');
    await tester.pump(const Duration(seconds: 2));
    expect(library.calls, isEmpty);
    await _tap(tester, '测试选图');
    expect(library.calls.map((call) => call.$1), ['/api/stickers/match']);
    expect(library.calls.single.$2, {'text': '考试成功'});
    expect(find.textContaining('命中关键词'), findsOneWidget);
    expect(find.textContaining('海豹拍手'), findsOneWidget);
  });

  testWidgets(
      'batch waits for confirmation, pauses between images and retries only failures',
      (tester) async {
    final library = _Library();
    final first = Completer<_Json>();
    final recognized = <String>[];
    final saved = <_Json>[];
    library.handle = (path, body) async {
      if (path == '/api/stickers/meaning') {
        saved.add(body);
        return {'ok': true};
      }
      expect(path, '/api/stickers/recognize');
      expect(body['confirm'], true);
      recognized.add(body['name'] as String);
      if (recognized.length == 1) return first.future;
      if (recognized.length == 2) return {'ok': false, 'error': '服务繁忙'};
      return {
        'ok': true,
        'metadata': {'meaning': '加油'}
      };
    };
    await library.mount(tester);
    await _tap(tester, '识别未标注图片（2 张）');
    expect(find.textContaining('2 张图片'), findsWidgets);
    expect(find.textContaining('费用'), findsWidgets);
    expect(library.calls, isEmpty);
    await _tap(tester, '开始识别');
    expect(recognized, ['开心/first.png']);
    await _tap(tester, '暂停');
    first.complete({
      'ok': true,
      'metadata': {'meaning': '庆祝'}
    });
    await tester.pumpAndSettle();
    expect(recognized, hasLength(1));
    expect(saved.single['pendingOnly'], true);
    expect(saved.single['metadata']['enabled'], false);
    expect(saved.single['metadata']['source'], 'ai');
    await _tap(tester, '继续');
    expect(find.text('服务繁忙'), findsOneWidget);
    await _tap(tester, '重试失败项');
    expect(recognized, hasLength(2));
    await _tap(tester, '确认重试');
    expect(recognized, ['开心/first.png', '开心/second.png', '开心/second.png']);
    expect(saved.map((row) => row['hash']), ['a' * 64, 'b' * 64]);
    expect(find.text('2 / 2'), findsOneWidget);
    await _tap(tester, '关闭');
  });

  testWidgets('cancelling recognition leaves pending images on this device',
      (tester) async {
    final library = _Library();
    await library.mount(tester);
    await _tap(tester, '识别未标注图片（2 张）');
    await _tap(tester, '取消');
    expect(library.calls.every((call) => call.$1 == '/api/stickers/status'),
        isTrue);
    expect(find.text('开始识别'), findsNothing);
  });

  testWidgets('sticker page reloads when kernel becomes ready and after restart',
      (tester) async {
    final library = _Library();
    library.handle = (path, body) async => {'ok': true, 'items': <_Json>[]};
    final controller = await library.mount(tester, online: false);
    expect(find.textContaining('请先启动内核'), findsWidgets);
    await controller.refreshStatus();
    await tester.pumpAndSettle();
    expect(library.calls.where((row) => row.$1 == '/api/stickers/status'),
        hasLength(1));
    expect(find.text('内核在线'), findsOneWidget);
    await controller.refreshStatus();
    await tester.pumpAndSettle();
    expect(library.calls.where((row) => row.$1 == '/api/stickers/status'),
        hasLength(1));
    library.calls.clear();
    await _tap(tester, '识别未标注图片（2 张）');
    expect(find.text('开始识别'), findsOneWidget);
    expect(library.calls, isEmpty);
    library.handle = (path, body) async => {'ok': true, 'nodeReady': false};
    await controller.refreshStatus();
    await tester.pumpAndSettle();
    await _tap(tester, '开始识别');
    expect(find.textContaining('未上传图片'), findsWidgets);
    expect(library.calls.any((row) => row.$1 == '/api/stickers/recognize'),
        isFalse);
    library.handle = (path, body) async => {'ok': true, 'items': <_Json>[]};
    await controller.refreshStatus();
    await tester.pumpAndSettle();
    expect(find.text('内核在线'), findsOneWidget);
  });

  testWidgets('filtered batch counts unique pending images even with tags',
      (tester) async {
    final library = _Library();
    (library.items.first['metadata'] as _Json)['keywords'] = ['考试成功'];
    await library.mount(tester);
    final search = find.byWidgetPredicate(
      (widget) =>
          widget is TextField && widget.decoration?.hintText == '搜索含义、动作或图中文字',
    );
    await tester.enterText(search, '考试成功');
    await tester.pumpAndSettle();
    await _tap(tester, '识别未标注图片（1 张）');
    expect(find.textContaining('发送 1 张图片'), findsOneWidget);
    expect(library.calls, isEmpty);
    await _tap(tester, '取消');
  });

  testWidgets('annotated category and unreadable images explain what to do',
      (tester) async {
    final library = _Library();
    library.items.removeRange(0, 3);
    library.items.add({..._image('broken', 'd'), 'hash': ''});
    await library.mount(tester);
    await _tap(tester, '开心');
    expect(find.textContaining('1 张无法读取'), findsWidgets);
    await _tap(tester, '识别未标注图片（0 张）');
    expect(find.text('没有待识别图片'), findsOneWidget);
    expect(find.textContaining('重新扫描'), findsWidgets);
    expect(library.calls, isEmpty);
  });

  testWidgets('single image recognition is a draft until saved',
      (tester) async {
    final library = _Library();
    library.handle = (path, body) async => {
          'ok': true,
          'metadata': {'meaning': '加油', 'source': 'ai'}
        };
    await library.mount(tester);
    await _tap(tester, '开心');
    final edit = find.byTooltip('编辑含义').first;
    await tester.ensureVisible(edit);
    await tester.tap(edit);
    await tester.pumpAndSettle();
    await _tap(tester, 'AI 识别预览');
    expect(library.calls, isEmpty);
    await _tap(tester, '预览结果');
    expect(library.calls.map((call) => call.$1), ['/api/stickers/recognize']);
    expect(library.calls.single.$2['confirm'], true);
    expect(find.textContaining('AI 草稿已载入'), findsOneWidget);
    await _tap(tester, '保存标注');
    final save = library.calls
        .singleWhere((row) => row.$1 == '/api/stickers/meaning')
        .$2;
    expect(save['metadata']['meaning'], '加油');
    expect(save['hash'], library.calls.first.$2['hash']);
  });
}
