import 'dart:math';

/// 包的 URL 始终按 POSIX 相对路径解析，不暴露本机安装目录。
/// WebView2 拦截 HTTPS 请求，WebKit 由每个视图注册独立的自定义协议。
class ThemeResourceOrigin {
  ThemeResourceOrigin._(this.entry, this.usesWebView2);

  factory ThemeResourceOrigin(String path, {required String platform}) {
    final webView2 = platform == 'windows';
    final random = Random.secure();
    final token = List.generate(
            4, (_) => random.nextInt(1 << 32).toRadixString(16).padLeft(8, '0'))
        .join();
    return ThemeResourceOrigin._(
      Uri(
        scheme: webView2 ? 'https' : 'whale$token',
        host: 'theme-$token.invalid',
        pathSegments: path.split('/'),
      ),
      webView2,
    );
  }

  final Uri entry;
  final bool usesWebView2;
  List<String> get customSchemes => usesWebView2 ? const [] : [entry.scheme];

  bool isEntry(Uri? uri) => uri?.toString() == entry.toString();

  String? resourcePath(Uri uri) {
    if (uri.scheme != entry.scheme ||
        uri.authority != entry.authority ||
        uri.pathSegments
            .any((part) => part.contains('/') || part.contains('\\'))) {
      return null;
    }
    return uri.pathSegments.join('/');
  }
}
