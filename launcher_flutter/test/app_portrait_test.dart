import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/main.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';

void main() {
  testWidgets(
      '1920x1080 default window shows all sidebar navigation without scroll',
      (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = LauncherAppController(
      platform: LauncherPlatform(Directory.systemTemp.path),
      api: LauncherApi(
        client: MockClient((request) async => http.Response(
              jsonEncode(<String, dynamic>{
                'ok': true,
                'config': <String, dynamic>{},
                'items': <dynamic>[],
                'emotions': <dynamic>[],
                'presets': <dynamic>[],
                'persona': <String, dynamic>{},
                'accounts': <dynamic>[],
              }),
              200,
            )),
      ),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(LauncherApp(controller: controller));
    await tester.pump(const Duration(milliseconds: 300));
    for (final label in const [
      '状态',
      '人设',
      '表情包',
      '语音发送',
      '朋友圈',
      '主动与提醒',
      '微信桥接',
      '诊断',
      '插件市场',
      '设置',
    ]) {
      expect(find.text(label).hitTestable(), findsWidgets, reason: label);
    }
    final sidebarScroll = tester.state<ScrollableState>(
      find.byType(Scrollable).first,
    );
    expect(sidebarScroll.position.maxScrollExtent, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Windows keeps an opaque full-size backing on resize and page changes',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = LauncherAppController(
      platform: LauncherPlatform(Directory.systemTemp.path),
      api: LauncherApi(
          client: MockClient((_) async => http.Response(
              '{"ok":true,"config":{},"accounts":[],"items":[]}', 200))),
    );
    addTearDown(controller.dispose);
    tester.view.physicalSize = const Size(1424, 881);
    await tester.pumpWidget(LauncherApp(controller: controller));
    final backing = find.byKey(const ValueKey('windows-window-background'));
    for (final (size, page) in [
      (const Size(1424, 881), LauncherPage.bridge),
      (const Size(1180, 768), LauncherPage.diagnostics),
      (const Size(1424, 881), LauncherPage.bridge),
    ]) {
      tester.view.physicalSize = size;
      controller.selectPage(page);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.getRect(backing), Offset.zero & size);
      expect(tester.widget<ColoredBox>(backing).color.a, 1);
      expect(tester.takeException(), isNull);
    }
  }, skip: !Platform.isWindows);

  testWidgets('persona fits inside the shell at 390 px', (tester) async {
    FlutterErrorDetails? details;
    final previousOnError = FlutterError.onError;
    FlutterError.onError = (value) {
      details = value;
      previousOnError?.call(value);
    };
    addTearDown(() => FlutterError.onError = previousOnError);
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = LauncherAppController(
      platform: LauncherPlatform(Directory.systemTemp.path),
      api: LauncherApi(
        client: MockClient((request) async => http.Response(
              jsonEncode(<String, dynamic>{
                'ok': true,
                'config': <String, dynamic>{},
                'items': <dynamic>[],
                'emotions': <dynamic>[],
                'presets': <dynamic>[],
                'persona': <String, dynamic>{},
                'accounts': <dynamic>[],
              }),
              200,
              headers: const <String, String>{
                'content-type': 'application/json; charset=utf-8',
              },
            )),
      ),
    );
    addTearDown(controller.dispose);
    controller.selectPage(LauncherPage.persona);
    await tester.pumpWidget(LauncherApp(controller: controller));
    await tester.pump(const Duration(milliseconds: 300));
    final exception = tester.takeException();
    if (exception is FlutterError) {
      debugPrint(exception.toStringDeep());
      debugPrint(details?.toString());
    }
    expect(exception, isNull);
  });
}
