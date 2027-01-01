import 'dart:async';

import 'package:flutter/services.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

/// 系统托盘只控制本窗口。插件不能确认 Windows 是否实际显示了图标，
/// 因而后台运行始终保留任务栏按钮，即使资源管理器重启也能恢复。
class WindowsLauncherTray with TrayListener {
  WindowsLauncherTray(this.requestClose);

  final void Function() requestClose;
  bool _disposed = false;

  Future<void> start() async {
    if (_disposed) return;
    trayManager.addListener(this);
    try {
      await trayManager.setIcon('windows/runner/resources/app_icon.ico');
      if (_disposed) return;
      await trayManager.setToolTip('鲸鲸');
      if (_disposed) return;
      await trayManager.setContextMenu(Menu(items: [
        MenuItem(key: 'open', label: '打开鲸鲸'),
        MenuItem(key: 'close', label: '退出鲸鲸…'),
      ]));
    } on MissingPluginException {
      await dispose();
    } on PlatformException {
      await dispose();
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    trayManager.removeListener(this);
    // 原生窗口销毁时插件也会清理图标，不让托盘异常卡住已确认的退出。
    await _optional(trayManager.destroy)
        .timeout(const Duration(seconds: 1), onTimeout: () {});
  }

  static Future<void> _optional(Future<void> Function() operation) async {
    try {
      await operation();
    } on MissingPluginException {
      // 托盘可选，缺少插件时保留任务栏入口。
    } on PlatformException {
      // 系统拒绝托盘或前台操作时仍可从任务栏操作。
    }
  }

  static Future<void> reveal() => _optional(() async {
        if (await windowManager.isMinimized()) await windowManager.restore();
        await windowManager.focus();
      });

  @override
  void onTrayIconMouseDown() {
    if (!_disposed) unawaited(reveal());
  }

  @override
  void onTrayIconRightMouseDown() {
    if (!_disposed) unawaited(_optional(trayManager.popUpContextMenu));
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    if (_disposed) return;
    if (menuItem.key == 'open') onTrayIconMouseDown();
    if (menuItem.key == 'close') requestClose();
  }
}
