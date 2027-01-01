import 'dart:async';

import 'package:flutter/services.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

enum TrayAction {
  start('启动鲸鲸'),
  stop('停止鲸鲸（保留窗口）'),
  restart('重启内核与桥接…'),
  bridge('重启微信桥接');

  const TrayAction(this.label);
  final String label;
}

class TrayStatus {
  const TrayStatus({
    required this.nodeUp,
    required this.nodeReady,
    required this.kernelOwned,
    required this.externalNode,
    required this.bridgeOnline,
    required this.bridgeOwned,
    required this.busy,
    required this.updateBlocked,
    required this.bridgeSupported,
  });

  final bool nodeUp,
      nodeReady,
      kernelOwned,
      externalNode,
      bridgeOnline,
      bridgeOwned;
  final bool busy, updateBlocked, bridgeSupported;

  String get tooltip {
    final kernel = externalNode ? '外部内核' : '内核';
    final state = nodeReady
        ? '运行中'
        : nodeUp || kernelOwned
            ? '未就绪'
            : '已停止';
    final bridge = bridgeOnline ? '在线' : '离线';
    return '鲸鲸 · $kernel$state · 桥接$bridge';
  }

  bool allows(TrayAction action) {
    if (busy) return false;
    final canLaunch =
        !updateBlocked && !externalNode && (!bridgeOnline || bridgeOwned);
    return switch (action) {
      TrayAction.start => canLaunch && !nodeUp && !kernelOwned && !bridgeOwned,
      TrayAction.restart => canLaunch && kernelOwned,
      TrayAction.bridge =>
        canLaunch && kernelOwned && nodeReady && bridgeSupported,
      TrayAction.stop => kernelOwned || bridgeOwned,
    };
  }
}

/// 系统托盘只控制本窗口。插件不能确认 Windows 是否实际显示了图标，
/// 因而后台运行始终保留任务栏按钮，即使资源管理器重启也能恢复。
class WindowsLauncherTray with TrayListener {
  WindowsLauncherTray(this.requestClose,
      {required this.status, required this.run});

  final TrayStatus Function() status;
  final Future<void> Function(TrayAction) run;
  bool _ready = false;
  bool _running = false;
  String? _tooltip;
  Set<TrayAction>? _enabled;

  void refresh() {
    if (!_ready || _disposed) return;
    final next = status().tooltip;
    if (_tooltip == next) return;
    _tooltip = next;
    unawaited(_optional(() => trayManager.setToolTip(next)));
  }

  Future<void> _syncMenu() async {
    final current = status();
    final enabled =
        TrayAction.values.where((a) => !_running && current.allows(a)).toSet();
    // Windows 插件每次设置菜单都会新建原生菜单，只在弹出前按需更新。
    if (_enabled?.length == enabled.length && enabled.containsAll(_enabled!)) {
      return;
    }
    await trayManager.setContextMenu(Menu(items: [
      MenuItem(key: 'open', label: '打开鲸鲸'),
      MenuItem.separator(),
      for (final action in TrayAction.values)
        MenuItem(
            key: action.name,
            label: action.label,
            disabled: !enabled.contains(action)),
      MenuItem.separator(),
      MenuItem(key: 'close', label: '退出鲸鲸…'),
    ]));
    _enabled = enabled;
  }

  Future<void> _dispatch(TrayAction action) async {
    if (_running || !status().allows(action)) return;
    _running = true;
    try {
      await run(action);
    } finally {
      _running = false;
    }
  }

  final void Function() requestClose;
  bool _disposed = false;

  Future<void> start() async {
    if (_disposed) return;
    trayManager.addListener(this);
    try {
      await trayManager.setIcon('windows/runner/resources/app_icon.ico');
      if (_disposed) return;
      _tooltip = status().tooltip;
      await trayManager.setToolTip(_tooltip!);
      if (_disposed) return;
      await _syncMenu();
      _ready = true;
      refresh();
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
    if (!_ready || _disposed) return;
    unawaited(_optional(() async {
      await _syncMenu();
      if (!_disposed) await trayManager.popUpContextMenu();
    }));
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    if (_disposed) return;
    if (!_ready || menuItem.disabled) return;
    for (final action in TrayAction.values) {
      if (menuItem.key == action.name) {
        unawaited(_dispatch(action));
        return;
      }
    }
    if (menuItem.key == 'open') onTrayIconMouseDown();
    if (menuItem.key == 'close') requestClose();
  }
}
