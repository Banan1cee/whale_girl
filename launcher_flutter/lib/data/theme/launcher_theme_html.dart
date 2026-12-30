/// Adds a restrictive policy to theme-owned HTML before it is loaded in a
/// WebView. Theme JavaScript may animate and render locally, but cannot make
/// network connections or embed remote content.
String secureLauncherThemeHtml(String html, {bool localWorkers = false}) {
  // 大图计算只用页面在内存中创建的脚本，沿用创建文档的 CSP。
  // 普通壁纸和旧版主题保留原有的子资源限制。
  final workers = localWorkers ? 'worker-src blob:; ' : '';
  final policy = "default-src 'none'; "
      "script-src 'self' 'unsafe-inline' 'unsafe-eval'; "
      "style-src 'self' 'unsafe-inline'; "
      "img-src 'self' data: blob:; "
      "font-src 'self' data:; "
      "media-src 'self' data: blob:; "
      "${workers}connect-src 'none'; frame-src 'none'; child-src 'none'; "
      "object-src 'none'; form-action 'none'; base-uri 'none'";
  final meta = '<meta http-equiv="Content-Security-Policy" content="$policy">';
  final head = RegExp(r'<head\b[^>]*>', caseSensitive: false);
  if (head.hasMatch(html)) {
    return html.replaceFirstMapped(head, (match) => '${match[0]}$meta');
  }
  final document = RegExp(r'<html\b[^>]*>', caseSensitive: false);
  if (document.hasMatch(html)) {
    return html.replaceFirstMapped(
        document, (match) => '${match[0]}<head>$meta</head>');
  }
  return '<head>$meta</head>$html';
}
