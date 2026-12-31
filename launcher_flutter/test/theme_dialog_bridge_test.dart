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
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/main.dart';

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
    final toggle =
        find.byTooltip(owner.config.isDark ? '切换浅色' : '切换深色').hitTestable();
    expect(toggle, findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(toggle);
      final clock = Stopwatch()..start();
      while (!owner.statusText.contains('已切换为') &&
          clock.elapsed < const Duration(seconds: 3)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pump();
    expect(theme().config, same(owner.config));
    expect(theme().colors.bg, isNot(before));
    expect(theme().tokens.dialogBorder, const Color(0xfff4d595));
    expect(owner.statusText, isNot(contains('恢复内置')));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('弹窗参数、未启用主题和并发请求的协议限制', () async {
    final dir = Directory.systemTemp.createTempSync('dialog-contract-');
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
            'pages': ['status']
          }
        })),
        allowExecutable: true);
    owner.activeTheme = package;
    final bridge = ThemeBridge(owner,
        isActive: () => true,
        openNative: (_) => fail('校验不能切页'),
        initializationPackage: package,
        presentDialog: (_) => fail('无效或忙碌的请求不能打开弹窗'));
    Future<Map<String, Object?>> call(
            String method, Map<String, Object?> params) =>
        bridge.callAsync({'method': method, 'params': params});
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
      {'kind': 'prompt', 'title': 'title', 'label': 'input', 'maxLength': 9000},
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
    final snapshot =
        (await call('dialogs.get', {'variant': 'notes'}))['result'] as Map;
    expect(snapshot['dark'], true);
    expect(snapshot['solid'], true);
    expect(snapshot['style']['border'], '#FFAABBCC');
    expect(snapshot['style']['surface'], '#FF122438');
    expect((await call('dialogs.configure', {'dark': 1}))['ok'], isFalse);
    expect(owner.themeDialogPreferences.dark, true);
    expect(owner.acquireThemeRuntimeOperation(), isTrue);
    try {
      expect(
          (await call(
              'dialogs.show', {'kind': 'alert', 'title': 'busy'}))['error'],
          {'code': 'BUSY'});
    } finally {
      owner.releaseThemeRuntimeOperation();
    }
    owner.activeTheme = null;
    expect(owner.themeDialogPreferences.dark, isNull);
    expect((await call('dialogs.catalog', {}))['error'],
        {'code': 'THEME_INACTIVE'});
  });
}
