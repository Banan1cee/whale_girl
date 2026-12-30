import 'dart:io';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import 'launcher_platform.dart';

/// 保存和停机完成后，Windows 必须由窗口线程销毁 WebView2 和图形资源。
/// 从 Dart 直接退出或只投递 WM_QUIT 都会跳过 WM_DESTROY。
Future<void> closeLauncherWindow(LauncherPlatform platform) async {
  if (platform.isWindows) {
    // 该版插件没有公开 initialize 的 Future。仅在退出时接收宿主给
    // 未完成创建请求的取消回执，真实创建失败仍交给原错误处理器。
    final dispatcher = PlatformDispatcher.instance;
    final previous = dispatcher.onError;
    dispatcher.onError = (error, stack) =>
        (error is PlatformException && error.code == 'whale.window_closed') ||
        (previous?.call(error, stack) ?? false);
    try {
      await windowManager.setPreventClose(false);
      await windowManager.close();
    } catch (_) {
      dispatcher.onError = previous;
      rethrow;
    }
    return;
  }
  exit(0);
}
