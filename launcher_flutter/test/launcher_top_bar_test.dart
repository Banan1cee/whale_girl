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
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/ui/shell/launcher_shell.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';

class _Controller extends LauncherAppController {
  _Controller(String root)
      : super(
          platform: LauncherPlatform(root,
              environment: const {'FLUTTER_TEST': 'true'}),
          api: LauncherApi(
              client: MockClient((_) async => http.Response('{"ok":true}', 200,
                  headers: {'content-type': 'application/json'}))),
          initialVersion: '4.9.3',
        );

  int themeChanges = 0, starts = 0, stops = 0, restarts = 0;

  @override
  Future<void> toggleTheme() async => themeChanges++;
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
    WidgetTester tester, double width) async {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final root = Directory.systemTemp.createTempSync('whale-top-bar-');
  final controller = _Controller(root.path);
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
  await tester.pumpWidget(LauncherTheme(
    colors: LauncherColors.dark(),
    config: controller.config,
    child: MaterialApp(
      theme: buildLauncherTheme(LauncherColors.dark()),
      home: LauncherShell(controller: controller, announcementInbox: inbox),
    ),
  ));
  await tester.pumpAndSettle();
  return (controller, inbox);
}

void main() {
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
    expect(controller.themeChanges, 1);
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
