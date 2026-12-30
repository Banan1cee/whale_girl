import 'dart:convert';

import 'package:path/path.dart' as p;

import 'launcher_theme_package.dart';

/// HTML 片段和配置经 SDK 读取，不作为可导航文档或可执行资源返回。
abstract final class ThemeWebAssets {
  static const minAppVersion = '4.10.0';
  static const maxTextBytes = 256 * 1024;
  static const text = {'.html', '.htm', '.json', '.txt'};
  static const extended = {...text, '.mjs', '.otf', '.ico', '.avif'};
  static const mimeTypes = {
    '.css': 'text/css',
    '.js': 'text/javascript',
    '.mjs': 'text/javascript',
    '.svg': 'image/svg+xml',
    '.png': 'image/png',
    '.jpg': 'image/jpeg',
    '.jpeg': 'image/jpeg',
    '.webp': 'image/webp',
    '.gif': 'image/gif',
    '.mp4': 'video/mp4',
    '.webm': 'video/webm',
    '.avif': 'image/avif',
    '.ico': 'image/x-icon',
    '.woff': 'font/woff',
    '.woff2': 'font/woff2',
    '.ttf': 'font/ttf',
    '.otf': 'font/otf',
  };

  static String extension(String path) => p.posix.extension(path).toLowerCase();
  static bool supports(String path) =>
      mimeTypes.containsKey(extension(path)) || text.contains(extension(path));
  static bool isText(String path) => text.contains(extension(path));

  static void validate(String path, List<int> bytes) {
    final ext = extension(path);
    if (!text.contains(ext) &&
        !const {'.css', '.js', '.mjs', '.svg'}.contains(ext)) {
      return;
    }
    if (text.contains(ext) && bytes.length > maxTextBytes) {
      throw LauncherThemeException('主题片段或配置超过 256 KiB：$path');
    }
    try {
      final value = utf8.decode(bytes);
      if (ext == '.json') jsonDecode(value);
    } on FormatException {
      throw LauncherThemeException(
          ext == '.json' ? '主题配置必须是 UTF-8 JSON：$path' : '主题文本必须为 UTF-8：$path');
    }
  }
}
