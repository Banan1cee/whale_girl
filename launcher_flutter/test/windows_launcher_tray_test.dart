import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:whale_launcher/platform/windows_launcher_tray.dart';

TrayStatus status(
        {bool owned = false,
        bool external = false,
        bool busy = false,
        bool blocked = false,
        bool foreignBridge = false,
        bool supported = true}) =>
    TrayStatus(
        nodeUp: owned || external,
        nodeReady: owned || external,
        kernelOwned: owned,
        externalNode: external,
        bridgeOnline: owned || foreignBridge,
        bridgeOwned: owned && !foreignBridge,
        busy: busy,
        updateBlocked: blocked,
        bridgeSupported: supported);

Future<void> unexpected(TrayAction action) async => fail('意外操作 $action');

void main() {
  test('仅对本窗口接管的服务开放操作，更新阻断时仍可停止', () {
    List<TrayAction> actions(TrayStatus s) =>
        TrayAction.values.where(s.allows).toList();
    expect(actions(status()), [TrayAction.start]);
    expect(actions(status(owned: true)),
        [TrayAction.stop, TrayAction.restart, TrayAction.bridge]);
    expect(actions(status(owned: true, blocked: true)), [TrayAction.stop]);
    expect(
        actions(status(owned: true, foreignBridge: true)), [TrayAction.stop]);
    expect(actions(status(owned: true, supported: false)),
        isNot(contains(TrayAction.bridge)));
    expect(actions(status(external: true)), isEmpty);
    expect(actions(status(owned: true, busy: true)), isEmpty);
    expect(actions(status(blocked: true)), isEmpty);
  });

  testWidgets('状态去重、菜单权限刷新、重复和过期点击保护', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    const channel = MethodChannel('tray_manager');
    final tips = <String>[];
    final menus = <List<dynamic>>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'setToolTip') {
        tips.add(call.arguments['toolTip'] as String);
      }
      if (call.method == 'setContextMenu') {
        menus.add(call.arguments['menu']['items'] as List<dynamic>);
      }
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    var current = status();
    final actions = <TrayAction>[];
    final icon = WindowsLauncherTray(() {},
        status: () => current,
        run: (a) async {
          actions.add(a);
        });
    await icon.start();
    icon.refresh();
    expect(tips, ['鲸鲸 · 内核已停止 · 桥接离线']);
    void click(TrayAction a) =>
        icon.onTrayMenuItemClick(MenuItem(key: a.name, label: a.label));
    click(TrayAction.start);
    click(TrayAction.start);
    await tester.pump();
    current = status(owned: true);
    icon.refresh();
    icon.refresh();
    icon.onTrayIconRightMouseDown();
    await tester.pump();
    expect(tips, ['鲸鲸 · 内核已停止 · 桥接离线', '鲸鲸 · 内核运行中 · 桥接在线']);
    expect(menus.length, 2);
    expect(
        menus.last.singleWhere((item) => item['label'] == '启动鲸鲸')['disabled'],
        isTrue);
    for (final a in [TrayAction.bridge, TrayAction.restart, TrayAction.stop]) {
      click(a);
      await tester.pump();
    }
    current = status(external: true);
    click(TrayAction.restart);
    await icon.dispose();
    current = status();
    click(TrayAction.start);
    icon.refresh();
    expect(actions, [
      TrayAction.start,
      TrayAction.bridge,
      TrayAction.restart,
      TrayAction.stop
    ]);
    expect(tips.length, 2);
  });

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
    final icon =
        WindowsLauncherTray(() => requests++, status: status, run: unexpected);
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
    final icon = WindowsLauncherTray(() => fail('不能自行退出'),
        status: status, run: unexpected);
    await icon.start();
    expect(trayManager.hasListeners, isFalse);
    expect(calls, ['setIcon', 'setToolTip', 'setContextMenu', 'destroy']);
  });
}
