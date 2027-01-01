import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:whale_launcher/platform/windows_launcher_tray.dart';

void main() {
  testWidgets('托盘恢复与退出请求分别处理，销毁后忽略迟到的点击', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    const tray = MethodChannel('tray_manager');
    const window = MethodChannel('window_manager');
    final calls = <String>[];
    for (final channel in [tray, window]) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    var requests = 0;
    final icon = WindowsLauncherTray(() => requests++);
    await icon.start();
    expect(trayManager.hasListeners, isTrue);
    icon.onTrayIconMouseDown();
    await tester.pump();
    icon.onTrayIconRightMouseDown();
    await tester.pump();
    icon.onTrayMenuItemClick(MenuItem(key: 'open', label: '打开鲸鲸'));
    await tester.pump();
    expect(requests, 0);
    final exit = MenuItem(key: 'close', label: '退出鲸鲸…');
    icon.onTrayMenuItemClick(exit);
    expect(requests, 1);
    await icon.dispose();
    await icon.dispose();
    icon.onTrayMenuItemClick(exit);
    icon.onTrayIconMouseDown();
    await tester.pump();
    expect(requests, 1);
    expect(trayManager.hasListeners, isFalse);
    expect(calls, [
      'setIcon',
      'setToolTip',
      'setContextMenu',
      'isMinimized',
      'restore',
      'focus',
      'popUpContextMenu',
      'isMinimized',
      'restore',
      'focus',
      'destroy',
    ]);
  });

  testWidgets('托盘菜单创建失败，移除监听和残留图标，不触发退出', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    const channel = MethodChannel('tray_manager');
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'setContextMenu') {
        throw PlatformException(code: 'fail');
      }
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final icon = WindowsLauncherTray(() => fail('不能自行退出'));
    await icon.start();
    expect(trayManager.hasListeners, isFalse);
    expect(calls, ['setIcon', 'setToolTip', 'setContextMenu', 'destroy']);
  });
}
