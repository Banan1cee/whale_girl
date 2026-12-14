/// Adds a restrictive policy to theme-owned HTML before it is loaded in a
/// WebView. Theme JavaScript may animate and render locally, but cannot make
/// network connections or embed remote content.
String secureLauncherThemeHtml(String html) {
  const policy = "default-src 'none'; "
      "script-src 'self' 'unsafe-inline' 'unsafe-eval'; "
      "style-src 'self' 'unsafe-inline'; "
      "img-src 'self' data: blob:; "
      "font-src 'self' data:; "
      "media-src 'self' data: blob:; "
      "connect-src 'none'; frame-src 'none'; child-src 'none'; "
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
