import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/main.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('launcher shell and navigation render', (tester) async {
    final directory = await Directory('.runtime').createTemp(
      'whale-launcher-integration-',
    );
    final client = MockClient((request) async {
      return Response(
        '{"ok":true,"nodeUp":false,"nodeReady":false,"port":8787}',
        200,
        headers: const <String, String>{
          'content-type': 'application/json; charset=utf-8',
        },
      );
    });
    final controller = LauncherAppController(
      platform: LauncherPlatform(directory.path),
      api: LauncherApi(client: client),
    );
    addTearDown(() async {
      controller.dispose();
      await directory.delete(recursive: true);
    });

    await tester.pumpWidget(LauncherApp(controller: controller));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('鲸鲸'), findsOneWidget);
    expect(find.text('状态'), findsWidgets);
    expect(find.text('插件市场'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);
  });
  testWidgets('native Windows portrait navigation and scroll regression',
      (tester) async {
    await windowManager.ensureInitialized();
    await windowManager.setMinimumSize(const Size(390, 508));
    await windowManager.setSize(const Size(880, 800));
    final directory =
        await Directory('.runtime').createTemp('whale-native-regression-');
    final controller = LauncherAppController(
        platform: LauncherPlatform(directory.path),
        api: LauncherApi(
            client: MockClient((request) async => Response(
                '{"ok":true,"config":{},"items":[],"emotions":[],"accounts":[],"persona":{},"presets":[]}',
                200,
                headers: {'content-type': 'application/json; charset=utf-8'}))));
    addTearDown(() async {
      controller.dispose();
      await directory.delete(recursive: true);
    });
    final captureKey = GlobalKey();
    final captures = Directory('.runtime/native-captures');
    await captures.create(recursive: true);
    for (final size in [
      const Size(1240, 800),
      const Size(880, 800),
      const Size(880, 508),
      const Size(600, 800),
      const Size(390, 800)
    ]) {
      await windowManager.setSize(size);
      await tester.pumpWidget(RepaintBoundary(
          key: captureKey, child: LauncherApp(controller: controller)));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
      final client = (captureKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary)
          .size;
      final outer = await windowManager.getSize();
      await windowManager.setSize(Size(outer.width + size.width - client.width,
          outer.height + size.height - client.height));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
      for (final page in [
        LauncherPage.status,
        LauncherPage.reminders,
        LauncherPage.diagnostics,
        LauncherPage.bridge,
        LauncherPage.settings,
        LauncherPage.persona,
        LauncherPage.stickers,
        LauncherPage.moments,
        LauncherPage.voice,
        LauncherPage.plugins,
      ]) {
        controller.selectPage(page);
        await tester.pumpWidget(RepaintBoundary(
            key: captureKey, child: LauncherApp(controller: controller)));
        await tester.pump(const Duration(milliseconds: 500));
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 150)));
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull, reason: '$page at $size');
        final boundary = captureKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
        expect(boundary.size.width, closeTo(size.width, 1),
            reason: 'client width');
        expect(boundary.size.height, closeTo(size.height, 1),
            reason: 'client height');
        final image = await boundary.toImage(pixelRatio: 1);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File(
                '${captures.path}/${page.name}-${size.width.toInt()}x${size.height.toInt()}.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
        final scroll = find.byType(SingleChildScrollView);
        if (scroll.evaluate().isNotEmpty) {
          await tester.drag(scroll.first, const Offset(0, -1000));
          await tester.pump(const Duration(milliseconds: 300));
          expect(tester.takeException(), isNull,
              reason: 'scroll $page at $size');
        }
      }
    }
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
      'native opaque modal confirms and cancels without scrolling actions away',
      (tester) async {
    await windowManager.ensureInitialized();
    final captureKey = GlobalKey();
    bool? result;
    for (final size in [const Size(390, 508), const Size(880, 508)]) {
      await windowManager.setSize(size);
      await tester.pumpWidget(RepaintBoundary(
          key: captureKey,
          child: LauncherTheme(
              colors: LauncherColors.dark(),
              config: const LauncherUiConfig(surfaceOpacity: 0.1),
              child: MaterialApp(
                  home: Scaffold(
                      body: Builder(
                          builder: (context) =>
                              LauncherButton('打开测试弹窗', onPressed: () async {
                                result = await showAppDialog(context,
                                    title: '不透明弹窗回归',
                                    body: List.filled(
                                            100, '长内容应独立滚动，底部按钮必须始终可点击。')
                                        .join('\n'),
                                    confirm: '确认操作',
                                    cancel: '取消操作');
                              })))))));
      await tester.pump(const Duration(milliseconds: 200));
      for (final confirm in [false, true]) {
        await tester.tap(find.text('打开测试弹窗'));
        await tester.pump(const Duration(milliseconds: 400));
        expect(
            tester.widget<Dialog>(find.byType(Dialog)).backgroundColor!.a, 1);
        expect(find.text('确认操作').hitTestable(), findsOneWidget);
        expect(find.text('取消操作').hitTestable(), findsOneWidget);
        final boundary = captureKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 1);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File(
                '.runtime/native-captures/dialog-${size.width.toInt()}x${size.height.toInt()}.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
        await tester.tap(find.text(confirm ? '确认操作' : '取消操作'));
        await tester.pump(const Duration(milliseconds: 400));
        expect(result, confirm);
        expect(find.byType(Dialog), findsNothing);
        expect(tester.takeException(), isNull);
      }
    }
    await tester.pumpWidget(const SizedBox());
  });
}
