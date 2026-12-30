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
import 'package:whale_launcher/ui/pages/persona_page.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

void main() {
  final requests = <Uri>[];
  final patches = <Map<String, dynamic>>[];
  var account = 'wxid_me';
  var configuredAccount = 'wxid_me_abcd';
  var resolvedAccount = 'wxid_me_abcd';
  Completer<void>? holdContacts;
  Completer<void>? holdPersona;
  var failed = false;
  final contacts = [
    {'name': 'Bella', 'remark': '朋友', 'wxid': 'wxid_One', 'wechatId': 'Sun'},
    {'name': 'bob', 'wxid': 'wxid_two'},
    {'name': 'Amber', 'wxid': 'wxid_three'},
    {'name': 'Bella', 'wxid': 'wxid_four'},
    {'name': 'B群', 'wxid': '123@chatroom'},
    {'name': 'B群2', 'wxid': 'other', 'isGroup': true},
    {'name': 'B自己', 'wxid': 'wxid_me'},
    {'name': 'B公众号', 'wxid': 'gh_test'},
    {'name': 'B助手', 'wxid': 'filehelper'},
    {'name': 'B重复', 'wxid': 'WXID_ONE'},
    {'name': 'B缺失'},
    {'name': 'B已绑定', 'wxid': 'wxid_bound'},
  ];
  var items = contacts;

  setUp(() {
    account = 'wxid_me';
    configuredAccount = 'wxid_me_abcd';
    resolvedAccount = 'wxid_me_abcd';
    holdContacts = null;
    holdPersona = null;
    failed = false;
    items = contacts;
  });

  Future<void> tap(WidgetTester tester, String text) async {
    final target = find.text(text).first;
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester,
      {bool configFails = false, bool showPicker = true}) async {
    requests.clear();
    patches.clear();
    tester.view.physicalSize = const Size(1240, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = LauncherApi(client: MockClient((request) async {
      final body = <String, dynamic>{'ok': true};
      switch ('${request.method} ${request.url.path}') {
        case 'GET /api/persona':
          final pending = holdPersona;
          holdPersona = null;
          await pending?.future;
          body['persona'] = {'name': '测试'};
        case 'GET /api/persona/presets':
          body['presets'] = <Object>[];
        case 'GET /api/config':
          if (configFails) return http.Response('{"ok":false}', 503);
          body['config'] = {
            'wechat': {'account': configuredAccount},
            'persona': {
              'master': {
                'wxids': ['wxid_bound']
              }
            },
          };
        case 'GET /api/wechat/accounts':
          body['wanted'] = configuredAccount;
          body['current'] = resolvedAccount;
          body['accounts'] = [
            {'account': 'wxid_me_abcd', 'wxid': 'wxid_me'},
            {'account': 'wxid_other_abcd', 'wxid': 'wxid_other'}
          ];
        case 'GET /api/wechat/contacts':
          requests.add(request.url);
          await holdContacts?.future;
          if (failed) return http.Response('{"ok":false}', 503);
          body['account'] = account;
          body['items'] = items;
        case 'POST /api/config':
          patches
              .add(jsonDecode(request.body)['patch'] as Map<String, dynamic>);
        case 'GET /api/settings' || 'POST /api/persona' || 'POST /api/settings':
          break;
        default:
          throw StateError('Unexpected ${request.url.path}');
      }
      return http.Response(jsonEncode(body), 200,
          headers: const {'content-type': 'application/json; charset=utf-8'});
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
          home: Scaffold(body: PersonaPage(controller: controller))),
    ));
    await tester.pumpAndSettle();
    expect(requests, isEmpty);
    if (configFails || !showPicker) return;
    await tap(tester, '添加主人');
    expect(find.text('绑定主人私聊'), findsOneWidget);
  }

  testWidgets('刷新人设期间保存了新名称，迟到的读取不能覆盖它', (tester) async {
    await open(tester, showPicker: false);
    final refresh = holdPersona = Completer<void>();
    await tester.tap(find.byType(RefreshButton).first);
    await tester.pump();
    expect(holdPersona, isNull);
    final name = find.byType(TextField).first;
    await tester.enterText(name, '新名称');
    expect(await AutoSaveForm.flushAll(), isTrue);
    expect(patches, hasLength(1));
    refresh.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(name).controller!.text, '新名称');
  });

  testWidgets('prefix filters local private chats and saves paired owners',
      (tester) async {
    await open(tester);
    expect(requests.single.queryParameters,
        {'type': 'user', 'includeWechatId': '1'});
    final search = find.descendant(
        of: find.byType(LauncherDialog), matching: find.byType(TextField));
    Future<void> filter(String input) async {
      await tester.enterText(search, input);
      await tester.pumpAndSettle();
    }

    expect(find.text('Amber'), findsOneWidget);
    await filter('B');
    expect(find.text('Amber'), findsNothing);
    expect(find.text('Bella'), findsNWidgets(2));
    expect(find.text('bob'), findsOneWidget);
    expect(find.byType(CheckboxListTile), findsNWidgets(3));
    await filter('朋');
    await tap(tester, 'Bella');
    await filter('SUN');
    expect(find.text('Bella'), findsOneWidget);
    await filter('wxid_tw');
    await tap(tester, 'bob');
    expect(requests, hasLength(1));
    expect(patches, isEmpty);
    await tap(tester, '确认绑定');
    expect(patches.single['persona.master.wxids'],
        ['wxid_bound', 'wxid_One', 'wxid_two']);
    expect(patches.single['persona.master.ownerContacts']['entries'], [
      {'name': '', 'wxid': 'wxid_bound', 'wechatId': ''},
      {'name': 'Bella', 'wxid': 'wxid_One', 'wechatId': 'Sun'},
      {'name': 'bob', 'wxid': 'wxid_two', 'wechatId': ''},
    ]);
    await tap(tester, '更换');
    await tap(tester, 'Amber');
    await tap(tester, '确认绑定');
    expect(patches.last['persona.master.wxids'],
        ['wxid_three', 'wxid_One', 'wxid_two']);
    await tap(tester, '删除');
    expect(patches.last['persona.master.wxids'], ['wxid_One', 'wxid_two']);
  });

  testWidgets('account changes, empty cache and cancel never grant access',
      (tester) async {
    account = 'wxid_other';
    await open(tester);
    expect(find.text('bob'), findsNothing);
    expect(find.textContaining('账号不一致'), findsOneWidget);
    account = 'wxid_me';
    items = [];
    await tap(tester, '重新读取');
    expect(find.textContaining('启动桥接'), findsOneWidget);
    items = contacts;
    await tap(tester, '重新读取');
    await tap(tester, 'bob');
    await tap(tester, '取消');
    expect(patches, isEmpty);
  });

  testWidgets('can complete a legacy binding by reselecting the same contact',
      (tester) async {
    await open(tester);
    expect(find.text('B已绑定'), findsNothing);
    await tap(tester, '取消');
    await tap(tester, '更换');
    await tap(tester, 'B已绑定');
    await tap(tester, '确认绑定');
    expect(patches.single['persona.master.names'], ['B已绑定']);
    expect(patches.single['persona.master.wxids'], ['wxid_bound']);
  });

  testWidgets('failed settings read cannot clear owners when saving persona',
      (tester) async {
    await open(tester, configFails: true);
    await tap(tester, '保存人设');
    expect(patches, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('changing account after selection invalidates pending owners',
      (tester) async {
    await open(tester);
    await tap(tester, 'bob');
    account = 'wxid_other';
    await tap(tester, '确认绑定');
    expect(patches, isEmpty);
    expect(find.textContaining('账号'), findsWidgets);
    expect(find.text('bob'), findsNothing);
    account = 'wxid_me';
    await tap(tester, '重新读取');
    await tap(tester, 'Amber');
    await tap(tester, '确认绑定');
    expect(
        patches.single['persona.master.wxids'], ['wxid_bound', 'wxid_three']);
  });

  testWidgets('a new configured account rejects the old contact cache',
      (tester) async {
    await open(tester);
    await tap(tester, 'bob');
    configuredAccount = 'wxid_other_abcd';
    await tap(tester, '确认绑定');
    expect(patches, isEmpty);
    expect(find.textContaining('配置已变化'), findsOneWidget);
  });

  for (final selector in ['我的小号', 'wxid_m']) {
    testWidgets('a unique selector resolves to the contact source: $selector',
        (tester) async {
      configuredAccount = selector;
      await open(tester);
      expect(find.text('bob'), findsOneWidget);
      await tap(tester, 'bob');
      await tap(tester, '确认绑定');
      expect(
          patches.single['persona.master.wxids'], ['wxid_bound', 'wxid_two']);
    });
  }

  testWidgets('an ambiguous or remapped account cannot bind cached contacts',
      (tester) async {
    configuredAccount = '我的小号';
    resolvedAccount = '';
    await open(tester);
    expect(find.textContaining('账号不一致'), findsOneWidget);
    resolvedAccount = 'wxid_me_abcd';
    await tap(tester, '重新读取');
    await tap(tester, 'bob');
    resolvedAccount = 'wxid_other_abcd';
    await tap(tester, '确认绑定');
    expect(find.textContaining('账号不一致'), findsOneWidget);
    expect(patches, isEmpty);
  });

  testWidgets('unknown source cannot authorize an owner', (tester) async {
    account = '';
    await open(tester);
    expect(find.textContaining('来源账号'), findsOneWidget);
    expect(find.byType(CheckboxListTile), findsNothing);
    expect(patches, isEmpty);
  });

  testWidgets('cancel during confirmation discards late results',
      (tester) async {
    await open(tester);
    await tap(tester, 'bob');
    final pending = holdContacts = Completer<void>();
    await tester.tap(find.text('确认绑定'));
    await tester.pump();
    expect(requests, hasLength(2));
    await tester.tap(find.text('取消'));
    await tester.pump();
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('添加主人'), findsOneWidget);
    expect(patches, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'a removed contact cannot be replaced by a namesake on confirmation',
      (tester) async {
    await open(tester);
    await tap(tester, 'bob');
    items = [
      {'name': 'bob', 'wxid': 'wxid_new'}
    ];
    await tap(tester, '确认绑定');
    expect(patches, isEmpty);
    expect(find.text('重新读取'), findsOneWidget);
  });

  testWidgets('reads again after a failure and filters the last of 5000 chats',
      (tester) async {
    failed = true;
    await open(tester);
    expect(find.textContaining('暂时读不到'), findsOneWidget);
    failed = false;
    items = [
      for (var i = 0; i < 4999; i++)
        {'name': '联系人$i', 'wxid': 'wxid_friend_$i'},
      {'name': '最后一位', 'wxid': 'wxid_last_abcd', 'wechatId': 'B-Last'},
    ];
    await tap(tester, '重新读取');
    expect(find.byType(CheckboxListTile).evaluate().length, lessThan(40));
    final search = find.descendant(
        of: find.byType(LauncherDialog), matching: find.byType(TextField));
    await tester.enterText(search, 'zzz');
    await tester.pumpAndSettle();
    expect(find.textContaining('没有匹配'), findsOneWidget);
    await tester.enterText(search, ' b-la ');
    await tester.pumpAndSettle();
    await tap(tester, '最后一位');
    await tap(tester, '确认绑定');
    // 首次失败、重读和确认各一次，筛选 5000 个联系人期间无额外请求。
    expect(requests, hasLength(3));
    expect(patches.single['persona.master.wxids'],
        ['wxid_bound', 'wxid_last_abcd']);
  });
}
