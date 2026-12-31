import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../data/theme/theme_web_document.dart';

/// 入口与壁纸共享一致的导航和资源边界。先安装 JS 桥接，再打开已校验的入口。
Widget buildThemeWebView({
  required ThemeWebDocument document,
  required bool transparent,
  required void Function() onLoadFailure,
  bool Function(InAppWebViewController controller)? onCreated,
  void Function(InAppWebViewController controller, WebUri? url)? onLoadStart,
  Future<void> Function(InAppWebViewController controller, WebUri? url)?
      onLoadStop,
  void Function(InAppWebViewController controller, WebResourceRequest request,
          WebResourceError error)?
      onReceivedError,
}) {
  final webView2 = document.origin.usesWebView2;
  OptionalMethodChannel? mouse;
  final view = InAppWebView(
    onWebViewCreated: (controller) async {
      try {
        if (onCreated?.call(controller) == false) return;
        if (webView2) {
          final id = controller.getViewId();
          if (id is int) {
            mouse = OptionalMethodChannel(
                'com.pichillilorenzo/custom_platform_view_$id');
          }
        }
        await controller.loadUrl(
            urlRequest: URLRequest(url: WebUri(document.url.toString())));
      } catch (_) {
        onLoadFailure();
      }
    },
    initialSettings: InAppWebViewSettings(
      javaScriptEnabled: true,
      javaScriptCanOpenWindowsAutomatically: false,
      supportMultipleWindows: false,
      allowFileAccess: false,
      allowFileAccessFromFileURLs: false,
      allowUniversalAccessFromFileURLs: false,
      disableDefaultErrorPage: true,
      cacheEnabled: false,
      incognito: true,
      transparentBackground: transparent,
      useShouldInterceptRequest: webView2,
      resourceCustomSchemes: document.origin.customSchemes,
      useShouldOverrideUrlLoading: true,
    ),
    shouldInterceptRequest:
        webView2 ? (_, request) => document.respond(request.url) : null,
    onLoadResourceWithCustomScheme:
        webView2 ? null : (_, request) => document.respondCustom(request.url),
    shouldOverrideUrlLoading: (_, action) async =>
        document.isEntry(action.request.url)
            ? NavigationActionPolicy.ALLOW
            : NavigationActionPolicy.CANCEL,
    onLoadStart: (controller, url) {
      if (document.isEntry(url)) onLoadStart?.call(controller, url);
    },
    onLoadStop: (controller, url) async {
      if (document.isEntry(url)) await onLoadStop?.call(controller, url);
    },
    onReceivedError: onReceivedError,
  );
  if (!webView2 || transparent) return view;

  // Windows 插件 0.7.0-beta.3 只在移动时更新光标，按键沿用旧位置。
  // 在同一通道先送本次事件的局部坐标，按键、触摸、焦点仍由插件处理。
  void position(PointerEvent event) {
    if (event.kind != PointerDeviceKind.mouse) return;
    final point = event.localPosition;
    unawaited(mouse?.invokeMethod<void>('setCursorPos', [point.dx, point.dy]));
  }

  return Stack(fit: StackFit.expand, children: [
    view,
    // 透明命中项排在视图前，不能消耗下方视图的事件。
    Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: position,
      onPointerUp: position,
    ),
  ]);
}
