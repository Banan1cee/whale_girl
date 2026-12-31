import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_announcement_inbox.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_announcements.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/data/plugins/plugin_market_service.dart';
import 'package:whale_launcher/data/theme/launcher_executable_theme.dart';
import 'package:whale_launcher/data/theme/launcher_theme_package.dart';
import 'package:whale_launcher/data/theme/theme_top_bar.dart';
import 'package:whale_launcher/main.dart' show LauncherApp;
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/shell/launcher_shell.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';

class _EmptyMarket extends PluginMarketService {
  _EmptyMarket(String root) : super(rootDirectory: root);

  @override
  Future<List<InstalledPlugin>> listInstalled() async => const [];
}

class _Controller extends LauncherAppController {
  _Controller(String root, {bool light = false})
      : super(
          platform: LauncherPlatform(root,
              environment: const {'FLUTTER_TEST': 'true'}),
          api: LauncherApi(
              client: MockClient((_) async => http.Response('{"ok":true}', 200,
                  headers: {'content-type': 'application/json'}))),
          initialVersion: '4.9.3',
          initialConfig: LauncherUiConfig(theme: light ? 'light' : 'dark'),
          pluginMarket: _EmptyMarket(root),
        );

  int starts = 0, stops = 0, restarts = 0;

  LauncherUiConfig? _saved;
  @override
  LauncherUiConfig get config => _saved ?? super.config;
  @override
  Future<void> updateConfig(LauncherUiConfig value, {String? message}) async {
    _saved = value;
    statusText = message ?? '';
    notifyListeners();
  }

  @override
  Future<void> startAll() async => starts++;
  @override
  Future<void> stopAll({bool force = false}) async => stops++;
  @override
  Future<void> restartAll() async => restarts++;
}

final _bar = find.byKey(const ValueKey('launcher-top-bar'));
Finder _text(String value) =>
    find.descendant(of: _bar, matching: find.text(value));
Finder _tip(String value) =>
    find.descendant(of: _bar, matching: find.byTooltip(value));

Future<(_Controller, LauncherAnnouncementInbox)> _pump(
    WidgetTester tester, double width,
    {bool light = false,
    double ratio = 1,
    double height = 900,
    bool useApp = false,
    ThemeTopBar? skin,
    bool appearancePage = false}) async {
  tester.view.physicalSize = Size(width * ratio, height * ratio);
  tester.view.devicePixelRatio = ratio;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final root = Directory.systemTemp.createTempSync('whale-top-bar-');
  final controller = _Controller(root.path, light: light);
  if (skin != null) {
    final package = LauncherThemePackage.parse(utf8.encode('''
      {"schema":1,"id":"top-test","name":"Top bar",
       "ui":{"chrome":{"controls":{"button":{"style":"text"}}}}}
    '''), allowExecutable: true);
    controller.activeTheme = package;
    controller.activeExecutableTheme = LauncherExecutableTheme(
      package: package,
      installDirectory: root.path,
      surfaces: const [],
      topBar: skin,
    );
  }
  final inbox = LauncherAnnouncementInbox(
    loadFeed: () async => LauncherAnnouncementFeed(items: [
      const LauncherAnnouncement(
          id: 'fixture', title: 'Test notice', body: 'Fixture body'),
    ]),
    markRead: (_) async => const <String, String>{},
  );
  addTearDown(() {
    controller.dispose();
    inbox.dispose();
    root.deleteSync(recursive: true);
  });
  if (useApp || appearancePage || skin != null) {
    if (appearancePage) controller.page = LauncherPage.themes;
    await tester.pumpWidget(LauncherApp(controller: controller));
    await tester.pumpAndSettle();
    return (controller, inbox);
  }
  final colors = light ? LauncherColors.light() : LauncherColors.dark();
  await tester.pumpWidget(LauncherTheme(
    colors: colors,
    config: controller.config,
    child: MaterialApp(
      theme: buildLauncherTheme(colors),
      home: LauncherShell(controller: controller, announcementInbox: inbox),
    ),
  ));
  await tester.pumpAndSettle();
  return (controller, inbox);
}

void main() {
  testWidgets('Appearance and Settings stay reachable at short desktop heights',
      (tester) async {
    final (controller, _) =
        await _pump(tester, 1266, height: 680, useApp: true);
    final appearance = find.byIcon(Icons.palette_outlined);
    expect(appearance.hitTestable(), findsOneWidget);
    expect(find.text('设置').hitTestable(), findsOneWidget);
    await tester.tap(appearance);
    await tester.pumpAndSettle();
    expect(controller.page, LauncherPage.themes);
    expect(find.text('自定义内置外观'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('4.6.1 wide top bar uses content widths and original typography',
      (tester) async {
    await _pump(tester, 1440);
    expect(tester.getSize(_bar).height, 58);
    final brand = _text('鲸鲸');
    final version = _text('v4.9.3');
    final brandWidget = tester.widget<Text>(brand);
    expect(brandWidget.style!.fontSize, 15);
    expect(brandWidget.style!.fontWeight, FontWeight.w600);
    final painter = TextPainter(
      text: TextSpan(text: brandWidget.data, style: brandWidget.style),
      textDirection: TextDirection.ltr,
    )..layout();
    expect(tester.getSize(brand).width, closeTo(painter.width, .01),
        reason: 'brand must hug its text instead of reserving 132 pixels');
    painter.dispose();
    expect(tester.getRect(brand).left, 65);
    expect(tester.getRect(version).left - tester.getRect(brand).right, 16);
    expect(tester.getRect(_tip('启动')).right, 1420);
    final actions = ['通知', '切换浅色', '设置', '重启', '启动'];
    for (var i = 0; i < actions.length; i++) {
      final rect = tester.getRect(_tip(actions[i]));
      expect(rect.center.dy, 28.5);
      if (i > 0) {
        expect(rect.left,
            greaterThanOrEqualTo(tester.getRect(_tip(actions[i - 1])).right));
      }
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('light logo and 150% hit targets match the 4.6.1 bar',
      (tester) async {
    await _pump(tester, 1424, light: true, ratio: 1.5);
    final logo =
        find.descendant(of: _bar, matching: find.byIcon(Icons.waves_rounded));
    expect(tester.widget<Icon>(logo).color, LauncherColors.light().bg);
    final status = _tip('查看内核、桥接与微信状态');
    expect(tester.getSize(status), const Size(123.5, 32));
    expect(tester.getRect(status).left - tester.getRect(_text('v4.9.3')).right,
        40);
    final hitTargets =
        find.descendant(of: _bar, matching: find.byType(InkWell));
    expect(hitTargets, findsNWidgets(6));
    for (final (i, tip, w, h) in [
      (1, '通知', 37.0, 33.0),
      (2, '切换深色', 37.0, 33.0),
      (3, '设置', 37.0, 33.0),
      (4, '重启', 67.0, 33.0),
      (5, '启动', 79.0, 35.0),
    ]) {
      final rect = tester.getRect(hitTargets.at(i));
      expect(rect, tester.getRect(_tip(tip)));
      expect(rect.size, Size(w, h));
      expect(rect.center.dy, 28.5);
      if (i > 1) {
        expect(rect.left - tester.getRect(hitTargets.at(i - 1)).right,
            i == 5 ? 8 : 0);
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'text-style theme retains a readable power button and explains built-in mode',
      (tester) async {
    final (controller, _) =
        await _pump(tester, 1280, skin: const ThemeTopBar());
    final button = _tip('启动');
    final icon = tester.widget<Icon>(find.descendant(
        of: button, matching: find.byIcon(Icons.power_settings_new_rounded)));
    final bg = tester
        .widget<Material>(
            find.descendant(of: button, matching: find.byType(Material)))
        .color!;
    final colors = LauncherTheme.of(tester.element(button)).colors;
    expect(contrastRatio(icon.color!, Color.alphaBlend(bg, colors.bgTop)),
        greaterThanOrEqualTo(LauncherThemePackage.textContrast));
    await tester.tap(_tip('切换内置外观为浅色（恢复内置后生效）'));
    await tester.pumpAndSettle();
    expect(controller.config.theme, 'light');
    expect(controller.activeTheme!.id, 'top-test');
    expect(controller.statusText, contains('恢复内置后生效'));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('HTML theme labels cannot push the controls off the right edge',
      (tester) async {
    final long = '鲸' * 30;
    final skin = ThemeTopBar.parse('''
      <template id="whale-topbar">
        <span data-slot="brand">$long</span>
        <button data-slot="restart">$long</button>
        <button data-slot="power">$long</button>
        <button data-slot="theme" style="background:#ABCDEF"></button>
      </template>''');
    expect(skin['theme'].background, const Color(0xffabcdef));
    await _pump(tester, 1120, skin: skin);
    expect(tester.takeException(), isNull);
    expect(_text(long), findsNWidgets(3));
    for (final label in tester.widgetList<Text>(_text(long))) {
      expect(label.overflow, TextOverflow.ellipsis);
    }
    expect(tester.getRect(_tip('启动')).right, 1100);
    expect(tester.getRect(_tip('通知')).left,
        greaterThan(tester.getRect(_tip('查看内核、桥接与微信状态')).right));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final (index, label, key) in [
    (0, '主题色', 'accentColor'),
    (1, '遮罩色', 'tintColor'),
    (2, '文字色', 'textColor'),
  ]) {
    testWidgets('内置外观的$label超长时保留草稿并阻止自动和手动保存', (tester) async {
      final (controller, _) = await _pump(tester, 1440, appearancePage: true);
      await tester.tap(find.text('自定义内置外观'));
      await tester.pumpAndSettle();
      final fields = find
          .byWidgetPredicate((w) => w is LauncherField && w.hint == '#RRGGBB');
      expect(fields, findsNWidgets(3));
      final save = find.text('保存外观');
      final error = find.text('请填写 6 位或 8 位十六进制颜色，留空使用默认值');
      final field = find.descendant(
          of: fields.at(index), matching: find.byType(TextField));
      await tester.ensureVisible(field);
      await tester.enterText(field, '#123456789');
      await tester.pump();
      expect(error, findsOneWidget);
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(controller._saved, isNull);
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(controller._saved, isNull);
      expect(tester.widget<TextField>(field).controller!.text, '#123456789');
      await tester.ensureVisible(field);
      await tester.enterText(field, '#2548AF');
      await tester.pump();
      expect(error, findsNothing);
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(controller.config.toJson()[key], '#2548AF');
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
      'top bar toggle updates the open appearance editor and keeps edits',
      (tester) async {
    final (controller, _) = await _pump(tester, 1440, appearancePage: true);
    await tester.tap(find.text('自定义内置外观'));
    await tester.pumpAndSettle();
    final dark = find.byWidgetPredicate(
        (w) => w is LauncherCheckbox && w.label.startsWith('深色模式'));
    expect(tester.widget<LauncherCheckbox>(dark).value, isTrue);
    final field = find.byType(TextField).first;
    await tester.enterText(field, '#2548AF');
    await tester.tap(_tip('切换浅色'));
    await tester.pumpAndSettle();
    expect(_tip('切换深色'), findsOneWidget);
    expect(tester.widget<LauncherCheckbox>(dark).value, isFalse);
    expect(tester.widget<TextField>(field).controller!.text, '#2548AF');
    await tester.ensureVisible(find.text('保存外观'));
    await tester.tap(find.text('保存外观'));
    await tester.pumpAndSettle();
    expect(controller.config.isDark, isFalse);
    expect(controller.config.accentColor, '#2548AF');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('window fits at 200% text with the full top bar and update link',
      (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _pump(tester, 1120, ratio: 1.5);
    expect(tester.takeException(), isNull);
    expect(tester.getRect(_tip('启动')).right, 1100);
    expect(tester.getRect(find.text('检查更新').first).right,
        lessThanOrEqualTo(LauncherTokens.sidebarWidth));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final width in [1120.0, 1119.0, 880.0, 360.0]) {
    testWidgets('4.6.1 compact breakpoint keeps actions reachable at $width',
        (tester) async {
      await _pump(tester, width);
      expect(_text('v4.9.3'), width >= 1120 ? findsOneWidget : findsNothing);
      expect(_text(width >= 1120 ? '内核未启动' : '未启动'), findsOneWidget);
      expect(_text('重启'), width >= 1120 ? findsOneWidget : findsNothing);
      expect(_text('启动'), width >= 1120 ? findsOneWidget : findsNothing);
      for (final action in ['通知', '切换浅色', '设置', '重启', '启动']) {
        await tester.ensureVisible(_tip(action));
        expect(
            tester.getRect(_tip(action)).center.dx, inInclusiveRange(0, width));
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
      'restored controls retain unread notices, navigation and lifecycle callbacks',
      (tester) async {
    final (controller, inbox) = await _pump(tester, 1440);
    await inbox.refresh();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('announcement-badge')), findsOneWidget);
    await tester.tap(_tip('通知（1 条未读）'));
    await tester.pumpAndSettle();
    expect(find.text('Test notice'), findsOneWidget);
    await tester.tap(find.text('关闭').last);
    await tester.pumpAndSettle();
    expect(inbox.unreadCount, 0);
    await tester.tap(_tip('切换浅色'));
    expect(controller.config.theme, 'light');
    await tester.tap(_tip('设置'));
    await tester.pumpAndSettle();
    expect(controller.page, LauncherPage.settings);
    await tester.tap(_tip('启动'));
    expect(controller.starts, 1);
    controller.snapshot = const LauncherRuntimeSnapshot(nodeUp: true);
    controller.page = LauncherPage.diagnostics;
    await tester.pumpWidget(const SizedBox.shrink());
    // Rebuild the real shell with the running snapshot without starting a process.
    await tester.pumpWidget(LauncherTheme(
      colors: LauncherColors.dark(),
      config: controller.config,
      child: MaterialApp(
          home:
              LauncherShell(controller: controller, announcementInbox: inbox)),
    ));
    await tester.pumpAndSettle();
    await tester.tap(_tip('停止'));
    expect(controller.stops, 1);
    await tester.tap(_tip('重启'));
    await tester.pumpAndSettle();
    expect(controller.restarts, 0);
    await tester.tap(find.text('重启').last);
    await tester.pumpAndSettle();
    expect(controller.restarts, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
