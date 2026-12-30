import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/app/theme/theme_settings_fields.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/data/theme/launcher_executable_theme.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/data/theme/theme_features.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/platform/voice_host.dart';
import 'package:whale_launcher/ui/pages/status_page.dart';
import 'package:whale_launcher/ui/pages/persona_page.dart';
import 'package:whale_launcher/ui/pages/stickers_page.dart';
import 'package:whale_launcher/ui/pages/voice_page.dart';
import 'package:whale_launcher/ui/pages/moments_page.dart';
import 'package:whale_launcher/ui/pages/reminders_page.dart';
import 'package:whale_launcher/ui/pages/bridge_page.dart';
import 'package:whale_launcher/ui/pages/diagnostics_page.dart';
import 'package:whale_launcher/ui/pages/plugins_page.dart';
import 'package:whale_launcher/ui/pages/themes_page.dart';
import 'package:whale_launcher/ui/pages/settings_page.dart';
import 'package:whale_launcher/ui/shell/launcher_shell.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_theme_surface.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

class _Voice extends VoiceHost {
  _Voice(super.root);
  @override
  Future<Map<String, dynamic>> call(String action,
      [Map<String, dynamic> body = const {}]) async {
    return {
      'settings': {'Enabled': false, 'Provider': 'sample', 'Voice': 'test'},
      'providers': <Object?>[],
      'devices': <Object?>[]
    };
  }
}

class _Desktop extends LauncherPlatform {
  _Desktop(super.path);
  @override
  VoiceHost get voiceHost => _Voice(rootDirectory);
  @override
  bool get isWindows => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ThemeSettingsFields schema;
  setUpAll(() async {
    // Loading the desktop schema uses a worker isolate outside the fake frame clock.
    schema = await ThemeSettingsFields.load();
  });
  for (final compact in [true, false]) {
    testWidgets('All features render inside one full theme, compact = $compact',
        (tester) async {
      tester.view.physicalSize =
          compact ? const Size(880, 508) : const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final dir = Directory.systemTemp.createTempSync('theme-features-');
      File('${dir.path}/stub.json')
          .writeAsStringSync('{"type":"text","text":"Theme test"}');
      final mock = MockClient((req) async => http.Response.bytes(
          utf8.encode(jsonEncode({
            'ok': true,
            'config': {
              'persona': {'name': 'Demo'}
            },
            'providers': <String, Object?>{},
            'items': <Object?>[],
            'accounts': <Object?>[],
            'presets': <Object?>[],
            'list': <Object?>[],
            'enabled': true,
            'contacts': <Object?>[]
          })),
          200,
          headers: {'content-type': 'application/json'}));
      final host = LauncherAppController(
        platform: _Desktop(dir.path),
        initialVersion: '4.10.0',
        api: LauncherApi(client: mock),
        pluginMarket: PluginMarketService(
            rootDirectory: dir.path,
            client: MockClient((_) async => http.Response('[]', 200))),
      );
      addTearDown(() {
        host.dispose();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      final package = LauncherThemePackage.parse(
          utf8.encode(jsonEncode({
            'schema': 1,
            'id': 'embedded-test',
            'name': 'Embedded test',
            'permissions': ['features.embed', 'features.invoke'],
            'ui': {
              'layout': 'full',
              'engine': 'html',
              'entry': 'ui/index.html',
              'fallback': 'native',
              'chrome': {
                'controls': {
                  'input': {'height': 46, 'radius': 14},
                  'button': {'radius': 18, 'height': 34},
                  'checkbox': {'style': 'switch', 'size': 21},
                  'dropdown': {'height': 38, 'radius': 14},
                }
              }
            },
          })),
          allowExecutable: true);
      // Compare the union of each page's themed groups with its built-in
      // controls in the same empty-account fixture. Tabs are checked by route.
      Set<String> controlNames(Finder parent) => {
            for (final widget in tester.widgetList<Widget>(find.descendant(
                of: parent,
                matching: find.byWidgetPredicate((w) =>
                    w is LauncherButton ||
                    w is LauncherCheckbox ||
                    w is FieldRow ||
                    w is RefreshButton ||
                    w is ButtonStyleButton ||
                    w is IconButton ||
                    w is SwitchListTile ||
                    w is CheckboxListTile ||
                    w is ActionChip))))
              switch (widget) {
                LauncherButton b => 'button|${b.label}',
                LauncherCheckbox c => 'checkbox|${c.label}',
                FieldRow f => 'row|${f.label}',
                RefreshButton r => 'refresh|${r.label}',
                ButtonStyleButton b when b.child is Text =>
                  'text|${(b.child as Text).data}',
                IconButton i when i.tooltip != null => 'icon|${i.tooltip}',
                CheckboxListTile t when t.title is Text =>
                  'check|${(t.title as Text).data}',
                SwitchListTile t when t.title is Text =>
                  'switch|${(t.title as Text).data}',
                ActionChip t when t.label is Text =>
                  'chip|${(t.label as Text).data}',
                _ => ''
              }
          }..remove('');
      final native = <String, Set<String>>{};
      final themed = <String, Set<String>>{};
      if (!compact) {
        const screens = <LauncherPage, Type>{
          LauncherPage.status: StatusPage,
          LauncherPage.persona: PersonaPage,
          LauncherPage.stickers: StickersPage,
          LauncherPage.voice: VoicePage,
          LauncherPage.moments: MomentsPage,
          LauncherPage.reminders: RemindersPage,
          LauncherPage.bridge: BridgePage,
          LauncherPage.diagnostics: DiagnosticsPage,
          LauncherPage.plugins: PluginsPage,
          LauncherPage.themes: ThemesPage,
          LauncherPage.settings: SettingsPage,
        };
        await tester.pumpWidget(MaterialApp(
            home: LauncherTheme(
                colors: LauncherColors.light(),
                tokens: LauncherChromeTokens.fromPackage(package),
                config: const LauncherUiConfig(),
                child: AnimatedBuilder(
                    animation: host,
                    builder: (context, _) =>
                        LauncherShell(controller: host)))));
        for (final page in LauncherPage.values) {
          host.selectPage(page);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 700));
          await tester.pump(const Duration(milliseconds: 300));
          if (page == LauncherPage.themes) {
            await tester.tap(find.text('自定义内置外观'));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 400));
          }
          final screen = find.byType(screens[page]!);
          expect(screen, findsOneWidget, reason: page.name);
          native[page.name] = controlNames(screen);
        }
        host.selectPage(LauncherPage.status);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 5));
      }
      host.activeTheme = package;
      host.activeExecutableTheme = LauncherExecutableTheme(
          package: package,
          installDirectory: dir.path,
          surfaces: const [
            LauncherThemeSurface(
                pages: {'status'},
                engine: LauncherThemeSurfaceEngine.widget,
                entry: 'stub.json',
                script: '',
                className: '',
                mode: 'replace')
          ]);
      await tester.pumpWidget(MaterialApp(
          home: LauncherTheme(
              colors: LauncherColors.light(),
              tokens: LauncherChromeTokens.fromPackage(package),
              config: const LauncherUiConfig(),
              child: LauncherShell(controller: host))));
      final surface = find.byType(LauncherThemeSurfaceHost);
      final original = tester.element(surface);
      Future<Map<String, Object?>> request(
          String name, Map<String, Object?> params) async {
        final result = Future.value(tester
                .widget<LauncherThemeSurfaceHost>(surface)
                .onThemeAsyncRequest!(
            {'method': 'features.$name', 'params': params}));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        return result;
      }

      const rect = {
        'x': .18,
        'y': .25,
        'width': .78,
        'height': .68,
        'still': true,
        'visible': true
      };
      expect(
          (await request('toolbar', {
            ...rect,
            'id': 'system.toolbar',
            'x': .5,
            'width': .45,
            'height': .09,
            'y': .03,
            'dark': compact
          }))['ok'],
          true);
      expect(find.byKey(const ValueKey('launcher-top-bar')), findsOneWidget);
      expect(find.byTooltip('设置'), findsOneWidget);
      await tester.tap(find.byTooltip('设置'));
      expect(host.page, LauncherPage.settings);
      expect(tester.element(surface), same(original));
      if (compact) {
        expect((await request('dismiss', {}))['ok'], true);
        expect((await request('describe', {'id': 'status.overview'}))['error'],
            {'code': 'FEATURE_INACTIVE'});
        for (final feature in ThemeFeature.catalog) {
          host.selectPage(LauncherPage.values.byName(feature.page));
          await tester.pump();
          final arg = {'id': feature.id};
          final response = await request('describe', arg);
          expect(response['ok'], true, reason: '${feature.id} $response');
          final model = response['result'] as Map;
          expect(model['id'], feature.id);
          expect(model['loading'], isA<bool>());
          expect(model['summary'], isEmpty, reason: 'No business grants');
          expect(model['items'], isEmpty);
          expect((model['actions'] as List).map((e) => e['action']),
              orderedEquals(feature.actions),
              reason: feature.id);
          expect(find.byType(ThemeFeatureScope), findsNothing);
          expect((await request('actions', arg))['ok'], false);
          expect(
              (await request('invoke',
                  {...arg, 'action': feature.actions.first}))['error'],
              {'code': 'FEATURE_UNAVAILABLE'});
          expect(tester.takeException(), isNull, reason: feature.id);
        }
        expect(
            (await request(
                'describe', {'id': 'settings.system', 'visible': true}))['ok'],
            false);
        expect(
            (await request('execute',
                {'id': 'settings.api.chat', 'action': 'save'}))['ok'],
            false);
        host.selectPage(LauncherPage.status);
        await tester.pump();
        const args = {'id': 'status.overview'};
        expect((await request('describe', args))['ok'], true);
        final pending = Future.value(tester
            .widget<LauncherThemeSurfaceHost>(surface)
            .onThemeAsyncRequest!({
          'method': 'features.execute',
          'params': {...args, 'action': 'refresh'}
        }));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(AlertDialog), findsOneWidget);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect((await pending)['error'], {'code': 'USER_CANCELLED'});
        expect((await request('dismiss', {}))['ok'], true);
      }
      final captions = <String, Map<String, String>>{};
      for (final f in ThemeFeature.catalog) {
        final view = {
          ...rect,
          'id': f.id,
          'dark': compact,
          'flat': compact,
          if (compact && f.actions.contains('refresh'))
            'headerActions': ['refresh', if (f.actions.contains('test')) 'test']
        };
        if (f == ThemeFeature.catalog.first) {
          final plan = {
            'ms': 300,
            'reflow': [0, 1],
            'frames': [
              [0, .12, 1, 0],
              [0, 0, 1, 1]
            ]
          };
          final moving = {...view, 'still': false, 'motion': plan};
          expect((await request('present', {...moving, 'staged': true}))['ok'],
              true);
          expect((await request('actions', {'id': f.id}))['ok'], false);
          expect((await request('present', moving))['ok'], true);
          final panel = find.byType(ThemeFeatureScope);
          final element = tester.element(panel);
          final start = tester.getTopLeft(panel);
          await tester.pump(const Duration(milliseconds: 100));
          final middle = tester.getTopLeft(panel);
          await tester.pump(const Duration(milliseconds: 300));
          final end = tester.getTopLeft(panel);
          expect(start.dy, greaterThan(middle.dy));
          expect(middle.dy, greaterThan(end.dy));
          final resized = {...moving, 'x': .1, 'width': .86};
          expect((await request('present', resized))['ok'], true);
          final left = tester.getTopLeft(panel).dx;
          await tester.pump(const Duration(milliseconds: 300));
          expect(tester.getTopLeft(panel).dx, lessThan(left));
          expect(tester.getTopLeft(panel).dy, closeTo(end.dy, .01));
          expect((await request('present', {...resized, 'frozen': true}))['ok'],
              true);
          expect((await request('actions', {'id': f.id}))['ok'], false);
          expect((await request('present', resized))['ok'], true);
          expect(tester.element(panel), same(element));
          expect((await request('actions', {'id': f.id}))['ok'], true);
          expect((await request('profile', {'ms': 249}))['ok'], false);
          expect((await request('dismiss', {}))['ok'], true);
        }
        expect((await request('present', view))['ok'], true, reason: f.id);
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull, reason: f.id);
        expect(tester.element(surface), same(original), reason: f.id);
        final scope =
            tester.widget<ThemeFeatureScope>(find.byType(ThemeFeatureScope));
        expect(scope.feature, same(f));
        expect(scope.bindings.commands.keys, unorderedEquals(f.actions),
            reason: f.id);
        if (!compact) {
          themed
              .putIfAbsent(f.page, () => <String>{})
              .addAll(controlNames(find.byType(ThemeFeatureScope)));
        }
        final commands = await request('actions', {'id': f.id});
        expect(commands['ok'], true, reason: f.id);
        final list = (commands['result'] as List).cast<Map<String, Object?>>();
        expect(list.map((v) => v['action']), orderedEquals(f.actions));
        captions[f.id] = {
          for (final item in list)
            item['action']! as String: item['label']! as String
        };
        for (final item in list) {
          expect(item.keys, unorderedEquals(['action', 'label', 'enabled']));
          expect(item['enabled'], isA<bool>());
          if (!compact) continue;
          final invocation = Future.value(tester
              .widget<LauncherThemeSurfaceHost>(surface)
              .onThemeAsyncRequest!({
            'method': 'features.invoke',
            'params': {'id': f.id, 'action': item['action']}
          }));
          if (item['enabled'] == true) {
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 300));
            final alert = find.byType(AlertDialog);
            expect(
                find.descendant(
                    of: alert, matching: find.text('主题请求${item["label"]}')),
                findsOneWidget,
                reason: f.id);
            await tester
                .tap(find.descendant(of: alert, matching: find.text('取消')));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 300));
            expect((await invocation)['error'], {'code': 'USER_CANCELLED'});
          } else {
            expect(
                (await invocation)['error'], {'code': 'FEATURE_UNAVAILABLE'});
          }
        }
        final fields = find.descendant(
            of: find.byType(ThemeFeatureScope), matching: find.byType(Text));
        expect(fields.evaluate().isNotEmpty, true, reason: f.id);
        if (!compact && f.id == 'stickers.gallery') {
          // Accept a reversible, local operation and prove that the action
          // and the built-in button update the very same selection state.
          expect(find.text('批量选择'), findsOneWidget);
          final accepted = Future.value(tester
              .widget<LauncherThemeSurfaceHost>(surface)
              .onThemeAsyncRequest!({
            'method': 'features.invoke',
            'params': {'id': f.id, 'action': 'select'},
          }));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          await tester.tap(find.widgetWithText(FilledButton, '继续'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          expect((await accepted)['ok'], true);
          expect(find.text('完成选择'), findsOneWidget);
          expect(scope.bindings.commands['select']!.label, '完成选择');
          await tester.tap(find.text('完成选择'));
          await tester.pump();
          expect(scope.bindings.commands['select']!.label, '批量选择');
        }
        if (f.id == 'persona.profile') {
          expect(find.text('内在性格'), findsOneWidget);
          expect(find.text('人设与预设'), findsNothing);
          final input = find.byType(EditableText).first;
          final node = tester.element(input);
          var searches = 0;
          final signal =
              tester.widget<LauncherThemeSurfaceHost>(surface).featureSearch!;
          void search() => searches++;
          signal.addListener(search);
          tester.widget<EditableText>(input).focusNode.requestFocus();
          await tester.pump();
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          expect(searches, 1);
          signal.removeListener(search);
          await request('present', {...view, 'visible': false});
          expect(find.byType(ThemeFeatureScope), findsNothing);
          await request('present', view);
          expect(tester.element(input), same(node));
          final denied = Future.value(tester
              .widget<LauncherThemeSurfaceHost>(surface)
              .onThemeAsyncRequest!({
            'method': 'features.invoke',
            'params': {'id': f.id, 'action': 'save'}
          }));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          expect(find.text('主题请求保存人设'), findsOneWidget);
          await tester.tap(find.text('取消'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          expect((await denied)['error'], {'code': 'USER_CANCELLED'});
        }
        if (f.id == 'persona.knowledge') {
          expect(find.text('内在性格'), findsNothing);
          expect(find.textContaining('知识库'), findsWidgets);
        }
        if (f.id == 'plugins.overview') {
          expect(find.text('本地安装'), findsOneWidget);
        }
        if (f.id == 'settings.api.chat') {
          expect(find.text('测试连接'), compact ? findsNothing : findsOneWidget);
          expect(scope.bindings.commands, contains('test'));
        }
        if (f.id == 'settings.admin') {
          expect(find.text('管理员魔咒'), findsOneWidget);
        }
      }
      if (!compact) {
        // 用空账号场景生成预览标签。登录后的动态文案仍以当前分区返回值为准。
        final file = File('examples/theme-dev/action-labels.json');
        if (Platform.environment['WHALE_EXPORT_THEME_CATALOG'] == '1') {
          file.writeAsStringSync(
              '${const JsonEncoder.withIndent('  ').convert(captions)}\n');
        }
        expect(jsonDecode(file.readAsStringSync()), captions);
        // Market categories become theme navigation tabs. The old icon-only
        // refresh is a named command in the installed-themes section.
        const replaced = {
          'button|概览': 'plugins.overview',
          'button|功能插件': 'plugins.plugins',
          'button|启动器主题': 'plugins.themes',
          'button|人设包': 'plugins.personas',
          'button|表情包': 'plugins.stickers',
        };
        for (final entry in replaced.entries) {
          expect(ThemeFeature.byId, contains(entry.value));
          expect(themed, contains(ThemeFeature.byId[entry.value]!.page));
          themed['plugins']!.add(entry.key);
        }
        expect(ThemeFeature.byId['themes.installed']!.actions,
            contains('refresh'));
        themed['themes']!.add('icon|刷新已安装主题');
        for (final page in native.keys) {
          expect(native[page], isNotEmpty, reason: page);
          final gap = native[page]!.difference(themed[page]!);
          expect(gap, isEmpty, reason: 'Missing builtin controls on $page');
        }
        final missing = <String>[];
        for (final entry in schema.targets.entries) {
          final result = await request('present',
              {...rect, 'id': entry.value, 'field': entry.key, 'dark': false});
          await tester.pump(const Duration(milliseconds: 300));
          expect(result['ok'], true, reason: entry.key);
          expect(tester.takeException(), isNull, reason: entry.key);
          if (entry.key == 'group.freeChatChance') {
            expect(find.textContaining('请先把群聊回复方式'), findsOneWidget);
          }
          if (entry.key == 'visionBaseUrl') {
            expect(find.textContaining('请先在看图服务商'), findsOneWidget);
          }
          if (find.byKey(ValueKey(entry.key)).evaluate().isEmpty) {
            missing.add(entry.key);
          }
        }
        expect(missing, isEmpty);
      }
      expect((await request('dismiss', {}))['ok'], true);
      expect(find.byType(ThemeFeatureScope), findsNothing);
      expect(tester.element(surface), same(original));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 25));
    });
  }
}
