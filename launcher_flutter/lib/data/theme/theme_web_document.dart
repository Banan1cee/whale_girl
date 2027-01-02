import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'launcher_executable_theme.dart';
import 'theme_resource_uri.dart';
import 'theme_web_assets.dart';

/// 各平台通过同一白名单读取内存快照。完整入口包含 CSP，HTML 片段仅供 SDK 读取。
class ThemeWebDocument {
  ThemeWebDocument(this.theme, this.entry, {String? platform})
      : origin = ThemeResourceOrigin(entry,
            platform: platform ?? Platform.operatingSystem);

  final LauncherExecutableTheme theme;
  final String entry;
  final ThemeResourceOrigin origin;
  Uri get url => origin.entry;
  bool isEntry(Uri? uri) => origin.isEntry(uri);

  (String, Uint8List)? lookupResource(Uri uri) {
    if (isEntry(uri)) {
      final html = theme.documents[entry];
      return html == null ? null : ('text/html', html);
    }
    final path = origin.resourcePath(uri);
    if (path == null || !theme.assets.contains(path)) return null;
    final type = ThemeWebAssets.mimeTypes[ThemeWebAssets.extension(path)];
    final data = theme.resources[path];
    return type == null || data == null ? null : (type, data);
  }

  Future<WebResourceResponse> respond(Uri uri) async {
    final resource = lookupResource(uri);
    if (resource == null) {
      return WebResourceResponse(
          data: Uint8List(0),
          contentType: 'text/plain',
          contentEncoding: '',
          statusCode: 403,
          reasonPhrase: 'Forbidden',
          headers: const {});
    }
    final (type, data) = resource;
    return WebResourceResponse(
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

  CustomSchemeResponse respondCustom(Uri uri) {
    final resource = lookupResource(uri);
    // 即使未声明也要结束 WebKit 的请求，避免某些平台一直等待回调。
    if (resource == null) {
      return CustomSchemeResponse(
          data: Uint8List(0), contentType: 'text/plain');
    }
    final (type, data) = resource;
    return CustomSchemeResponse(
        data: data,
        contentType: type,
        contentEncoding:
            type.startsWith('text/') || type == 'image/svg+xml' ? 'utf-8' : '');
  }
}
