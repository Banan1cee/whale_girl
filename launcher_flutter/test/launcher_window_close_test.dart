import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/app/launcher_theme.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/data/config/launcher_ui_config.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/platform/windows_host_platform.dart';
import 'package:whale_launcher/ui/shell/launcher_shell.dart';
import 'package:whale_launcher/ui/tokens/launcher_tokens.dart';
import 'package:whale_launcher/ui/widgets/launcher_widgets.dart';
import 'package:window_manager/window_manager.dart';

void main() {
  testWidgets('Windows 取消或后台保留窗口，退出保存失败能重试且只关闭一次', (tester) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final root = Directory.systemTemp.createTempSync('launcher-close-');
    addTearDown(() => root.deleteSync(recursive: true));
    Directory('${root.path}/data').createSync();
    final controller = LauncherAppController(
      platform: LauncherPlatform(root.path,
          environment: const {'FLUTTER_TEST': 'true'},
          hostPlatform: WindowsHostPlatform()),
      api: LauncherApi(
        client: MockClient((_) async => http.Response('{"ok":false}', 200)),
        localRead: (_) async => {'ok': false},
      ),
    );
    addTearDown(controller.dispose);
    final calls = <MethodCall>[];
    var minimized = false;
    final dispatcher = PlatformDispatcher.instance;
    final previous = dispatcher.onError;
    addTearDown(() => dispatcher.onError = previous);
    dispatcher.onError = (_, __) => false;
    const channel = MethodChannel('window_manager');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'isMinimized') return minimized;
      if (call.method == 'minimize') minimized = true;
      if (call.method == 'restore') minimized = false;
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final key = GlobalKey<AutoSaveFormState>();
    final retry = Completer<void>();
    var attempts = 0;
    final colors = LauncherColors.dark();
    await tester.pumpWidget(LauncherTheme(
      colors: colors,
      config: const LauncherUiConfig(),
      child: MaterialApp(
        theme: buildLauncherTheme(colors),
        home: Scaffold(
          body: AutoSaveForm(
            key: key,
            save: () async {
              if (++attempts == 1) throw const FormatException('请重试');
              await retry.future;
            },
            child: LauncherShell(controller: controller),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final listener = tester.state(find.byType(LauncherShell)) as WindowListener;
    Future<void> choose(String action) async {
      listener.onWindowClose();
      listener.onWindowClose();
      await tester.pumpAndSettle();
      expect(find.text('最小化到后台'), findsOneWidget);
      expect(find.text('退出鲸鲸'), findsOneWidget);
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
    }

    await choose('取消');
    expect(controller.exiting, isFalse);
    expect(attempts, 0);
    await choose('最小化到后台');
    expect(attempts, 0);
    expect(minimized, isTrue);
    expect(controller.exiting, isFalse);
    // 不启动定时保存，单独验证退出路径触发的持久化。
    key.currentState!.restoreDraft();
    await choose('退出鲸鲸');
    expect(minimized, isFalse);
    expect(calls.where((c) => c.method == 'restore'), hasLength(1));
    expect(find.textContaining('尚未保存'), findsOneWidget);
    expect(controller.exiting, isFalse);
    await choose('退出鲸鲸');
    listener.onWindowClose();
    await tester.pump();
    expect(attempts, 2);
    expect(calls.map((c) => c.method),
        everyElement(isIn(['isMinimized', 'restore', 'focus', 'minimize'])));
    calls.clear();
    retry.complete();
    await tester.pumpAndSettle();
    expect(controller.exiting, isTrue);
    expect(calls.map((c) => c.method), ['setPreventClose', 'close']);
    expect(calls.first.arguments, {'isPreventClose': false});
    bool handled(String code) =>
        dispatcher.onError!(PlatformException(code: code), StackTrace.current);
    expect(handled('whale.window_closed'), isTrue);
    expect(handled('other'), isFalse);
    listener.onWindowClose();
    await tester.pump();
    expect(calls, hasLength(2));
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
