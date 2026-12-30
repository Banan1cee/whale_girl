import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:path/path.dart' as p;

import 'launcher_executable_theme.dart';

/// WebView2 的 NavigateToString 丢弃 baseUrl。让入口和清单资源在同一
/// 临时来源下解析，所有请求由宿主响应，不开端口，也不暴露安装目录。
class ThemeWebDocument {
  ThemeWebDocument(this.theme, String entry, this.html)
      : _htmlBytes = utf8.encode(html),
        url = Uri(
          scheme: 'https',
          host: 'theme-${Random.secure().nextInt(1 << 32)}.invalid',
          pathSegments: p.split(entry),
        );

  final LauncherExecutableTheme theme;
  final Uri url;
  final String html;
  final Uint8List _htmlBytes;

  static const _mimeTypes = {
    '.css': 'text/css',
    '.js': 'text/javascript',
    '.svg': 'image/svg+xml',
    '.png': 'image/png',
    '.jpg': 'image/jpeg',
    '.jpeg': 'image/jpeg',
    '.webp': 'image/webp',
    '.gif': 'image/gif',
    '.woff': 'font/woff',
    '.woff2': 'font/woff2',
    '.ttf': 'font/ttf',
  };

  bool isEntry(Uri? uri) => uri?.toString() == url.toString();

  Future<WebResourceResponse> respond(Uri uri) async {
    if (isEntry(uri)) {
      return _response('text/html', _htmlBytes);
    }
    if (uri.scheme == url.scheme && uri.authority == url.authority) {
      final path = uri.pathSegments.join('/');
      final type = _mimeTypes[p.extension(path).toLowerCase()];
      final data = theme.resources[path];
      if (type != null && data != null && theme.assets.contains(path)) {
        return _response(type, data);
      }
    }
    return WebResourceResponse(
        data: Uint8List(0),
        contentType: 'text/plain',
        contentEncoding: '',
        statusCode: 403,
        reasonPhrase: 'Forbidden',
        headers: const {});
  }

  WebResourceResponse _response(String type, Uint8List data) =>
      WebResourceResponse(
        data: data,
        contentType: type.startsWith('text/') ? '$type; charset=utf-8' : type,
        contentEncoding: '',
        statusCode: 200,
        reasonPhrase: 'OK',
        headers: const {
          'Cache-Control': 'no-store',
          'X-Content-Type-Options': 'nosniff'
        },
      );
}
