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
  testWidgets('Windows 表单保存失败保留窗口，重试完成后只请求一次原生关闭', (tester) async {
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
    final dispatcher = PlatformDispatcher.instance;
    final previous = dispatcher.onError;
    addTearDown(() => dispatcher.onError = previous);
    dispatcher.onError = (_, __) => false;
    const channel = MethodChannel('window_manager');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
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
    key.currentState!.changed();
    listener.onWindowClose();
    await tester.pumpAndSettle();
    expect(find.textContaining('尚未保存'), findsOneWidget);
    expect(controller.exiting, isFalse);
    expect(calls, isEmpty);
    listener.onWindowClose();
    listener.onWindowClose();
    await tester.pump();
    expect(attempts, 2);
    expect(calls, isEmpty);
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
