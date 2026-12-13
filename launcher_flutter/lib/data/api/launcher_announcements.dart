import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'remote_feed.dart';

class LauncherAnnouncement {
  const LauncherAnnouncement(
      {required this.title, required this.body, this.level = 'info'});
  final String title;
  final String body;
  final String level;
}

/// Static announcement feed with an offline cache; it never depends on the kernel.
class LauncherAnnouncements {
  LauncherAnnouncements(this.dataDirectory);
  final String dataDirectory;

  static const _sources = <String>[
    'https://raw.githubusercontent.com/whalegirl12/whale_girl/main/website/content/announcements.json',
    'https://cdn.jsdelivr.net/gh/whalegirl12/whale_girl@main/website/content/announcements.json',
    'https://wgirl.zyyc.cc/content/announcements.json',
  ];

  Future<List<LauncherAnnouncement>> load(
      {Duration timeout = const Duration(seconds: 4)}) async {
    final cacheFile = File(p.join(dataDirectory, 'announcements-cache.json'));
    final localFile = File(p.join(dataDirectory, 'announcements.json'));
    String? cached;
    var localOverride = false;
    try {
      if (await localFile.exists()) {
        cached = await localFile.readAsString();
        localOverride = true;
      }
      if (cached == null && await cacheFile.exists()) {
        cached = await cacheFile.readAsString();
        final info = await cacheFile.stat();
        if (_validFeed(cached) &&
            DateTime.now().difference(info.modified) <
                const Duration(hours: 6)) {
          return _parse(cached);
        }
      }
    } catch (_) {}
    if (localOverride && cached != null) return _parse(cached);

    final raw = await firstValidFeed(
        _sources, (raw) => _validFeed(raw) ? raw : null, timeout);
    if (raw == null) {
      if (cached != null && _validFeed(cached)) return _parse(cached);
      throw const HttpException('无法获取公告');
    }
    try {
      await cacheFile.parent.create(recursive: true);
      await cacheFile.writeAsString(raw, flush: true);
    } catch (_) {
      // 缓存目录只读时仍应展示已经获取的公告。
    }
    return _parse(raw);
  }

  bool _validFeed(String raw) {
    try {
      final value = jsonDecode(raw);
      return value is Map<String, dynamic> &&
          value['manifest_version'] is int &&
          value['announcements'] is List;
    } catch (_) {
      return false;
    }
  }

  List<LauncherAnnouncement> _parse(String raw) {
    try {
      final value = jsonDecode(raw);
      if (value is! Map<String, dynamic> || value['announcements'] is! List) {
        return const [];
      }
      return (value['announcements'] as List)
          .whereType<Map<String, dynamic>>()
          .map((item) {
            final title = '${item['title'] ?? ''}'.trim();
            final body = '${item['body'] ?? ''}'.trim();
            return LauncherAnnouncement(
                title: title, body: body, level: '${item['level'] ?? 'info'}');
          })
          .where((item) => item.title.isNotEmpty || item.body.isNotEmpty)
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }
}
