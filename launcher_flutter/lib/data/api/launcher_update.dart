import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'remote_feed.dart';

class LauncherUpdate {
  const LauncherUpdate(this.version, this.epoch, this.notes);
  final String version;
  final int epoch;
  final String notes;
  static const releases = 'https://github.com/whalegirl12/whale_girl/releases';
  static const _sources = [
    '$releases/latest/download/release-manifest.json',
    'https://raw.githubusercontent.com/whalegirl12/whale_girl/main/release-manifest.json',
  ];
  static final _version = RegExp(r'^\d{1,9}\.\d{1,9}(?:\.\d{1,9}){0,2}$');

  static LauncherUpdate? parse(String raw) {
    final data = jsonDecode(raw);
    if (data is! Map || (data['channel'] ?? 'stable') != 'stable') return null;
    final version = data['brand_latest'] ?? data['latest'];
    final epoch = data['epoch'] ?? 0;
    if (version is! String ||
        !_version.hasMatch(version) ||
        (data['target'] ?? version) != version ||
        epoch is! int ||
        epoch < 0) {
      return null;
    }
    return LauncherUpdate(
        version, epoch, '${data['release_notes'] ?? ''}'.trim());
  }

  bool newerThan(String current, int localEpoch) {
    if (!_version.hasMatch(current)) throw const FormatException('版本号无效');
    if (localEpoch > 0 && epoch != localEpoch) {
      return epoch > localEpoch && version != current;
    }
    List<int> parts(String text) => [...text.split('.').map(int.parse), 0, 0];
    final local = parts(current), remote = parts(version);
    for (var i = 0; i < 4; i++) {
      if (remote[i] != local[i]) return remote[i] > local[i];
    }
    return false;
  }

  static Future<String> check(String root, String current) async {
    final (manifest, metadata) = await (
      firstValidFeed(_sources, parse, const Duration(seconds: 4)),
      File(p.join(root, 'package.json')).readAsString(),
    ).wait;
    if (manifest == null) throw const FormatException('无法读取更新清单');
    final epoch = jsonDecode(metadata)['updateEpoch'] as int? ?? 0;
    if (!manifest.newerThan(current, epoch)) return '当前版本 $current，暂无可用更新。';
    return '发现新版本 ${manifest.version}（当前 $current）\n\n${manifest.notes}\n\n请在发布页下载安装包，运行后可选择覆盖更新或更换目录。';
  }
}
