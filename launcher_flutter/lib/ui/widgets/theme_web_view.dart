import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../data/theme/theme_web_document.dart';

/// 入口与壁纸共享一致的导航和资源边界。先安装 JS 桥接，再打开已校验的入口。
InAppWebView buildThemeWebView({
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
  return InAppWebView(
    onWebViewCreated: (controller) async {
      try {
        if (onCreated?.call(controller) == false) return;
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
}
