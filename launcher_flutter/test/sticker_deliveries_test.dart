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
import 'package:whale_launcher/ui/widgets/contact_picker.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

typedef _Json = Map<String, dynamic>;

class _Controller extends LauncherAppController {
  _Controller(LauncherApi api)
      : super(platform: LauncherPlatform(Directory.systemTemp.path), api: api) {
    snapshot = const LauncherRuntimeSnapshot(
        nodeUp: true, nodeReady: true, verifiedWechatAccount: 'sender-a');
  }
  void switchAccount() {
    snapshot = snapshot.copyWith(verifiedWechatAccount: 'sender-b');
    notifyListeners();
  }
}

Widget _themed(Widget child) => LauncherTheme(
      colors: LauncherColors.dark(),
      config: const LauncherUiConfig(),
      child: MaterialApp(home: Scaffold(body: child)),
    );

class _Harness {
  final _Json row = {
    'id': 'original',
    'attemptId': 'original',
    'status': 'failed',
    'source': 'plugin_file',
    'phase': 'resolve',
    'reason': 'ambiguous_title',
    'updatedAt': DateTime.now().millisecondsSinceEpoch,
    'expiresAt':
        DateTime.now().add(const Duration(hours: 23)).millisecondsSinceEpoch,
    'label': '小林',
    'canRetry': false,
    'blocked': 'refresh_required',
    'trace': '#12345678',
  };
  final _Json contacts = {
    'ok': true,
    'updatedAt': DateTime.now().millisecondsSinceEpoch,
    'complete': true,
    'counts': {'users': 590, 'groups': 8, 'unknown': 5, 'excluded': 3},
    'refreshRequestedAt': 0,
    'refreshCompletedRequest': 0,
  };
  final retries = <_Json>[];
  bool empty = false;
  bool ready = true;
  bool fail = false;
  int refreshes = 0;
  String? rejection;
  Completer<void>? hold;
  late final _Controller controller;

  void resolved() => row.addAll({
        'label': '小林（常用）',
        'canRetry': true,
        'blocked': '',
      });

  Future<http.Response> _handle(http.Request request) async {
    final path = request.url.path;
    http.Response response(_Json data, [int status = 200]) =>
        http.Response(jsonEncode(data), status,
            headers: {'content-type': 'application/json; charset=utf-8'});
    switch (path) {
      case '/api/stickers/status':
        return response(
            {'ok': true, 'enabled': true, 'pending': 0, 'emotions': <_Json>[]});
      case '/api/stickers/packs/list':
        return response({'ok': true, 'items': <_Json>[]});
      case '/api/stickers/recent':
        expect(request.method, 'GET');
        if (fail) return response({'ok': false}, 503);
        return response({
          'ok': true,
          'accountReady': ready,
          'items': empty || !ready ? <_Json>[] : [row]
        });
      case '/api/wechat/contacts':
        expect(request.url.queryParameters, {'refreshStatus': '1'});
        return response(contacts);
      case '/api/wechat/contacts/refresh':
        expect(request.method, 'POST');
        refreshes++;
        contacts['refreshRequestedAt'] = 19;
        return response({'ok': true, 'requestedAt': 19}, 202);
      case '/api/stickers/retry':
        expect(request.method, 'POST');
        retries.add(jsonDecode(request.body) as _Json);
        await hold?.future;
        if (rejection != null) {
          return response({'ok': false, 'error': rejection}, 409);
        }
        row.addAll({
          'canRetry': false,
          'blocked': 'not_failed',
          'status': 'queued',
          'attemptId': 'attempt',
          'phase': 'unknown',
          'reason': ''
        });
        return response({
          'ok': true,
          'item': {'id': 'attempt', 'status': 'queued'}
        }, 202);
      default:
        throw StateError('unexpected $path');
    }
  }

  Future<void> mount(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1040, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    controller = _Controller(LauncherApi(client: MockClient(_handle)));
    addTearDown(controller.dispose);
    await tester.pumpWidget(_themed(StickersPage(controller: controller)));
    await tester.pumpAndSettle();
    await tap(tester, '最近发图');
  }
}

Future<void> tap(WidgetTester tester, String text) async {
  final button = find.widgetWithText(LauncherButton, text).last;
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('队列为空时仍可查看同名失败，受理、旧回包和部分同步均不解锁', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    expect(find.textContaining('收件人同名，请在微信设置唯一备注后刷新联系人'), findsOneWidget);
    expect(find.textContaining('个人 590'), findsOneWidget);
    expect(find.textContaining('群聊 8'), findsOneWidget);
    expect(find.textContaining('关系未知 5'), findsOneWidget);
    expect(find.textContaining('插件本地图片'), findsOneWidget);
    expect(find.textContaining('目标解析'), findsOneWidget);
    expect(find.textContaining('#12345678'), findsOneWidget);
    expect(find.textContaining('剩余'), findsOneWidget);
    expect(find.text('补发原图'), findsNothing);
    await tap(tester, '刷新联系人');
    expect(h.refreshes, 1);
    expect(find.textContaining('正在刷新联系人'), findsOneWidget);
    h.contacts['complete'] = false;
    await tap(tester, '刷新列表');
    expect(find.textContaining('同步不完整'), findsOneWidget);
    h.contacts.addAll({'complete': true, 'refreshCompletedRequest': 18});
    h.resolved();
    await tap(tester, '刷新列表');
    expect(find.text('补发原图'), findsNothing);
    h.contacts.addAll({'refreshRequestedAt': 0, 'refreshCompletedRequest': 19});
    await tap(tester, '刷新列表');
    expect(find.text('小林（常用）'), findsOneWidget);
    expect(find.text('上次失败 · 目标解析 · 收件人同名'), findsOneWidget);
    expect(find.textContaining('当前已唯一匹配'), findsOneWidget);
    final list = find.descendant(
        of: find.byType(LauncherDialog), matching: find.byType(ListView));
    expect(tester.getSize(list).height, lessThan(350));
    expect(find.text('补发原图'), findsOneWidget);
    expect(h.retries, isEmpty);
    await tap(tester, '关闭');
  });

  testWidgets('刷新未收到完整回包时提示重试，关闭窗口后不再自动请求', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    await tap(tester, '刷新联系人');
    await tester.pump(const Duration(seconds: 61));
    await tester.pumpAndSettle();
    expect(find.textContaining('尚未收到完整同步结果'), findsOneWidget);
    await tap(tester, '刷新联系人');
    expect(h.refreshes, 2);
    await tap(tester, '关闭');
    await tester.pump(const Duration(minutes: 2));
    expect(h.refreshes, 2);
    expect(h.retries, isEmpty);
  });

  testWidgets('只提交原图与尝试编号，双击、排队和确认均不能再发', (tester) async {
    final h = _Harness()
      ..resolved()
      ..hold = Completer<void>();
    await h.mount(tester);
    await tester.tap(find.text('补发原图'));
    await tester.tap(find.text('补发原图'));
    await tester.pump();
    expect(h.retries, [
      {'id': 'original', 'attemptId': 'original'}
    ]);
    h.hold!.complete();
    await tester.pumpAndSettle();
    expect(find.text('排队中'), findsOneWidget);
    expect(find.text('已确认'), findsNothing);
    expect(find.text('补发原图'), findsNothing);
    h.row['status'] = 'confirmed';
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.text('已确认'), findsOneWidget);
    expect(h.retries.length, 1);
    await tap(tester, '关闭');
  });

  testWidgets('丢回执提示查微信和草稿，断线保留已知状态，换号清空', (tester) async {
    final h = _Harness();
    h.row.addAll({
      'status': 'unconfirmed',
      'reason': 'receipt_missing',
      'phase': 'receipt',
      'blocked': 'check_wechat',
      'canRetry': false
    });
    await h.mount(tester);
    expect(find.text('待核实'), findsOneWidget);
    expect(find.textContaining('微信会话和草稿'), findsOneWidget);
    h.fail = true;
    await tap(tester, '刷新列表');
    expect(find.text('待核实'), findsOneWidget);
    expect(find.textContaining('上次'), findsOneWidget);
    h.controller.switchAccount();
    await tester.pumpAndSettle();
    expect(find.text('小林'), findsNothing);
    h.fail = false;
    h.ready = false;
    await tap(tester, '刷新列表');
    expect(find.textContaining('核验微信账号'), findsOneWidget);
    h.empty = true;
    h.ready = true;
    await tap(tester, '刷新列表');
    expect(find.textContaining('暂无发图记录'), findsOneWidget);
    expect(h.retries, isEmpty);
    await tap(tester, '关闭');
  });

  testWidgets('过期、原图缺失、授权撤销和服务器拒绝均不能显示成功', (tester) async {
    final h = _Harness()
      ..resolved()
      ..rejection = '原图已删除、已替换或已停用';
    await h.mount(tester);
    await tap(tester, '补发原图');
    expect(find.textContaining('原图已删除'), findsOneWidget);
    expect(find.text('已确认'), findsNothing);
    h.row.addAll({'blocked': 'image_unavailable', 'canRetry': false});
    await tap(tester, '刷新列表');
    expect(find.text('补发原图'), findsNothing);
    h.row['blocked'] = 'grant_revoked';
    await tap(tester, '刷新列表');
    expect(find.textContaining('插件授权'), findsOneWidget);
    h.row['expiresAt'] = 1;
    await tap(tester, '刷新列表');
    expect(find.text('小林（常用）'), findsNothing);
    expect(h.retries.length, 1);
    await tap(tester, '关闭');
  });

  testWidgets('联系人选择器用备注区分同名，显示匹配数并保留关系未知的标记', (tester) async {
    await tester.pumpWidget(_themed(Builder(
        builder: (context) => LauncherButton('选择联系人',
            onPressed: () =>
                showContactPicker(context, title: '联系人', contacts: const [
                  {
                    'wxid': 'fixture-a',
                    'name': '小林',
                    'remark': '常用备注',
                    'relationship': 'unknown'
                  },
                  {'wxid': 'fixture-b', 'name': '小林', 'relationship': 'friend'},
                ])))));
    await tap(tester, '选择联系人');
    expect(find.text('常用备注（小林）'), findsOneWidget);
    expect(find.textContaining('关系未知'), findsOneWidget);
    await tester.enterText(find.byType(EditableText).first, '常用');
    await tester.pumpAndSettle();
    expect(find.textContaining('匹配 1 / 2'), findsOneWidget);
    await tap(tester, '取消');
  });
}
