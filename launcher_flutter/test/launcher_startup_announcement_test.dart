import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:whale_launcher/app/launcher_controller.dart';
import 'package:whale_launcher/data/api/launcher_announcements.dart';
import 'package:whale_launcher/data/api/launcher_api.dart';
import 'package:whale_launcher/main.dart';
import 'package:whale_launcher/platform/launcher_platform.dart';
import 'package:whale_launcher/platform/windows_host_platform.dart';

const noticeId = '2026-12-main-repository-restored-startup';
const noticeTitle = '鲸鲸主仓库已恢复，感谢大家一路支持';

void main() {
  for (final popup in [true, false]) {
    testWidgets(
        popup ? 'Windows 首次启动显示恢复公告，关闭后重开只在铃铛里回看' : '关闭自动弹窗后铃铛仍有未读角标，打开后记录已读',
        (tester) async {
      tester.view.physicalSize = const Size(1240, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      // 保留真实启动分支，首帧的关闭保护需要与公告检查一同运行。
      const channel = MethodChannel('window_manager');
      final messenger = tester.binding.defaultBinaryMessenger;
      const tray = MethodChannel('tray_manager');
      final trayCalls = <String>[];
      messenger.setMockMethodCallHandler(tray, (call) async {
        trayCalls.add(call.method);
        if (!popup) throw MissingPluginException();
        if (call.method == 'setIcon') {
          expect(call.arguments['iconPath'], endsWith('app_icon.ico'));
        }
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(tray, null));
      final closeGuards = <bool>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'setPreventClose') throw MissingPluginException();
        closeGuards.add(call.arguments['isPreventClose'] as bool);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final root = Directory.systemTemp.createTempSync('whale-notice-launch-');
      addTearDown(() => root.deleteSync(recursive: true));
      final data = Directory('${root.path}/data')..createSync();
      final state = File('${data.path}/announcements-state.json');
      File('${root.path}/package.json')
          .writeAsStringSync('{"version":"4.6.3.2","updateEpoch":1}');
      File('${data.path}/announcements.json').writeAsStringSync(jsonEncode({
        'schema': 1,
        'manifest_version': 6,
        'config': {
          'popups_enabled': popup,
          'max_popups_per_launch': 1,
          'popup_delay_ms': 0,
        },
        'announcements': [
          {
            'id': noticeId,
            'title': noticeTitle,
            'body': '主仓库已恢复访问，感谢大家的支持。',
            'min_version': '4.2.0',
            'action': 'open_url',
            'url': 'https://github.com/Banan1cee/whale_girl',
          },
        ],
      }));

      Future<void> start() async {
        final controller = LauncherAppController(
          platform: LauncherPlatform(root.path,
              environment: const {}, hostPlatform: WindowsHostPlatform()),
          api: LauncherApi(
            client: MockClient((_) async => http.Response('{"ok":false}', 200)),
            localRead: (_) async => {'ok': false},
          ),
        );
        addTearDown(controller.dispose);
        await tester.pumpWidget(LauncherApp(controller: controller));
        await tester.pumpAndSettle();
      }

      // 等文件 I/O 完成，虚拟时钟单独前进不会驱动系统文件读写。
      Future<void> waitFor(bool Function() ready) async {
        for (var attempt = 0; attempt < 60 && !ready(); attempt++) {
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)));
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.pumpAndSettle();
      }

      await start();
      expect(trayCalls, contains('setIcon'));
      if (popup) {
        expect(trayCalls,
            containsAllInOrder(['setIcon', 'setToolTip', 'setContextMenu']));
      } else {
        expect(trayCalls, isNot(contains('setContextMenu')));
      }
      if (popup) {
        await waitFor(() => find.text(noticeTitle).evaluate().isNotEmpty);
        expect(find.text(noticeTitle), findsOneWidget);
        await tester.tap(find.text('知道了'));
      } else {
        final unread = find.byTooltip('通知（1 条未读）');
        await waitFor(() => unread.evaluate().isNotEmpty);
        expect(unread, findsOneWidget);
        expect(find.text(noticeTitle), findsNothing);
        await tester.tap(unread);
        await tester.pumpAndSettle();
        expect(find.text(noticeTitle), findsOneWidget);
        await tester.tap(find.text('关闭'));
      }
      await waitFor(state.existsSync);
      // Windows 原子替换后文件可能短暂被占用。用全新实例按启动时的逻辑重读磁盘。
      final reader = LauncherAnnouncements(
        data.path,
        rootDirectory: root.path,
        sources: const [],
      );
      final saved = await tester.runAsync(() => reader.loadFeed());
      expect(saved?.readIds, contains(noticeId));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      if (popup) expect(trayCalls.last, 'destroy');
      await start();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.text(noticeTitle), findsNothing);
      await tester.tap(find.byTooltip('通知'));
      await waitFor(
          () => find.textContaining(noticeTitle).evaluate().isNotEmpty);
      expect(find.textContaining(noticeTitle), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(closeGuards, [true, true]);
      expect(tester.takeException(), isNull);
    });
  }
}
