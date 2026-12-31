import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/app/theme/theme_bridge.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/theme/launcher_executable_theme.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/main.dart';
import 'package:whale_launcher/ui/widgets/launcher_theme_surface.dart';

void main() {
  testWidgets(
      'a dialog-only theme inherits the native appearance while toggling',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('dialog-only-');
    final owner = LauncherAppController(
      platform: LauncherPlatform(dir.path),
      api: LauncherApi(
          client: MockClient((_) async => http.Response('{"ok":true}', 200))),
    );
    addTearDown(() {
      owner.dispose();
      dir.deleteSync(recursive: true);
    });
    owner.activeTheme = LauncherThemePackage.parse(utf8.encode(jsonEncode({
      'schema': 1,
      'id': 'evening-dialog',
      'name': '夜航',
      'dialog': {
        'border': '#F4D595',
        'confirm': {'text': '好'}
      }
    })));
    await tester.pumpWidget(LauncherApp(controller: owner));
    LauncherTheme theme() =>
        tester.widget<LauncherTheme>(find.byType(LauncherTheme).first);
    expect(theme().config, same(owner.config));
    final before = theme().colors.bg;
    await tester.runAsync(owner.toggleTheme);
    await tester.pump();
    expect(theme().config, same(owner.config));
    expect(theme().colors.bg, isNot(before));
    expect(theme().tokens.dialogBorder, const Color(0xfff4d595));
    expect(owner.statusText, isNot(contains('恢复内置')));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final full in [true, false]) {
    testWidgets(
        'dialog API uses current theme only and returns values in full=$full',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final dir = Directory.systemTemp.createTempSync('dialog-shell-');
      File('${dir.path}/stub.json')
          .writeAsStringSync('{"type":"text","text":"Test"}');
      final owner = LauncherAppController(
          platform: LauncherPlatform(dir.path),
          api: LauncherApi(
              client:
                  MockClient((_) async => http.Response('{"ok":true}', 200))));
      addTearDown(() {
        owner.dispose();
        dir.deleteSync(recursive: true);
      });
      final package = LauncherThemePackage.parse(
          utf8.encode(jsonEncode({
            'schema': 1,
            'id': 'custom-popups',
            'name': 'Popup Test',
            'dialog': {
              'surface': '#ffffff',
              'body': {'color': '#122438'},
              'dark': {
                'surface': '#122438',
                'body': {'color': '#ffffff'}
              },
              'variants': {
                'notes': {
                  'title': {'text': '编辑 · {text}'}
                }
              }
            },
            'ui': {
              'engine': 'html',
              'entry': 'ui/index.html',
              if (full) ...{'layout': 'full', 'fallback': 'native'} else
                'pages': ['status']
            }
          })),
          allowExecutable: true);
      owner.activeTheme = package;
      owner.activeExecutableTheme = LauncherExecutableTheme(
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
      await tester.pumpWidget(LauncherApp(controller: owner));
      Future<Map<String, Object?>> call(
              String method, Map<String, Object?> params) async =>
          tester
              .widget<LauncherThemeSurfaceHost>(
                  find.byType(LauncherThemeSurfaceHost))
              .onThemeAsyncRequest!({'method': method, 'params': params});
      final capabilities =
          (await call('capabilities.get', {}))['result'] as Map;
      expect(capabilities['dialogs'], isTrue);
      final pending = ThemeBridge(owner,
          isActive: () => true,
          openNative: (_) {},
          initializationOnly: true,
          initializationPackage: package);
      expect(
          (await pending.callAsync({
            'method': 'dialogs.show',
            'params': {'kind': 'confirm', 'title': 'draft'}
          }))['ok'],
          isFalse);
      final catalog = (await call('dialogs.catalog', {}))['result'];
      expect(catalog, themeDialogContract);
      expect((await call('dialogs.catalog', {'value': true}))['ok'], isFalse);
      expect(owner.themeDialogPreferences.style.isEmpty, isTrue);
      for (final invalid in [
        {'kind': 'alert', 'title': '', 'method': 'anything'},
        {
          'kind': 'prompt',
          'title': 'title',
          'label': 'input',
          'maxLength': 9000
        },
        {
          'kind': 'choice',
          'title': 'title',
          'actions': [
            {'id': 'a', 'label': 'A'},
            {'id': 'a', 'label': 'B'}
          ]
        },
        {
          'kind': 'alert',
          'title': 'title',
          'style': {'html': 'untrusted'}
        },
      ]) {
        expect((await call('dialogs.show', invalid))['error'],
            {'code': 'INVALID_PARAMS'});
      }
      expect(
          (await call('dialogs.configure', {
            'dark': true,
            'still': true,
            'solid': true,
            'style': {
              'border': '#aabbcc',
              'confirm': {'corner': 18},
              'dark': {
                'byTitle': {
                  '另存为预设': {
                    'title': {'text': '人设 · {text}'},
                    'actions': {
                      '存为副本': {'text': '创建副本', 'icon': 'save'}
                    }
                  }
                }
              }
            }
          }))['ok'],
          isTrue);
      await tester.pumpAndSettle();
      final snapshot =
          (await call('dialogs.get', {'variant': 'notes'}))['result'] as Map;
      expect(snapshot['dark'], true);
      expect(snapshot['solid'], true);
      expect(snapshot['style']['border'], '#FFAABBCC');
      expect(snapshot['style']['surface'], '#FF122438');
      expect((await call('dialogs.configure', {'dark': 1}))['ok'], isFalse);
      expect(owner.themeDialogPreferences.dark, true);
      final prompt = call('dialogs.show', {
        'kind': 'prompt',
        'title': '标题',
        'variant': 'notes',
        'initial': 'before',
        'label': '备注',
        'confirm': '提交',
        'cancel': '放弃'
      });
      await tester.pumpAndSettle();
      expect(find.text('编辑 · 标题'), findsOneWidget);
      expect(Theme.of(tester.element(find.byType(TextField))).brightness,
          Brightness.dark);
      expect(
          (await call(
              'dialogs.show', {'kind': 'alert', 'title': 'busy'}))['error'],
          {'code': 'BUSY'});
      await tester.enterText(find.byType(TextField), 'new value');
      await tester.tap(find.text('提交'));
      await tester.pumpAndSettle();
      expect((await prompt)['result'], 'new value');
      final choice = call('dialogs.show', {
        'kind': 'choice',
        'title': '选择',
        'style': {
          'actions': {
            'two': {'text': '自定义选项'}
          }
        },
        'actions': [
          {'id': 'one', 'label': '选项一'},
          {'id': 'two', 'label': '选项二', 'role': 'confirm'}
        ]
      });
      await tester.pumpAndSettle();
      await tester.tap(find.text('自定义选项'));
      await tester.pumpAndSettle();
      expect((await choice)['result'], 'two');
      final confirm = call('dialogs.show', {
        'kind': 'confirm',
        'title': '关闭？',
        'message': '未保存',
        'cancel': '返回',
        'style': {
          'confirm': {'text': '继续'}
        }
      });
      await tester.pumpAndSettle();
      expect(find.text('继续'), findsOneWidget);
      await tester.tap(find.text('返回'));
      await tester.pumpAndSettle();
      expect((await confirm)['result'], false);
      for (final title in ['另存为预设', '新建工作区']) {
        final copy = call('dialogs.show', {
          'kind': 'confirm',
          'title': title,
          'confirm': '存为副本',
          'message': '核对数据'
        });
        await tester.pumpAndSettle();
        final customized = title == '另存为预设';
        expect(find.text(customized ? '人设 · 另存为预设' : title), findsOneWidget);
        await tester.tap(find.text(customized ? '创建副本' : '存为副本'));
        await tester.pumpAndSettle();
        expect((await copy)['result'], true);
      }
      final alert = call(
          'dialogs.show', {'kind': 'alert', 'title': '提示', 'message': '已保存'});
      await tester.pumpAndSettle();
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect((await alert)['result'], true);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      owner.activeTheme = null;
      expect(owner.themeDialogPreferences.dark, isNull);
    });
  }
}
