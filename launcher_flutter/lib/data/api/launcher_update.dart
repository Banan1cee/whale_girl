import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'remote_feed.dart';

class LauncherUpdate {
  const LauncherUpdate(this.version, this.epoch, this.notes,
      [this.details = '', this.manifestVersion = 0]);
  final String details;
  final String version;
  final int epoch;
  final String notes;
  final int manifestVersion;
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
    final manifestVersion = data['manifest_version'] ?? 0;
    if (version is! String ||
        !_version.hasMatch(version) ||
        (data['target'] ?? version) != version ||
        epoch is! int ||
        epoch < 0 ||
        manifestVersion is! int ||
        manifestVersion < 0) {
      return null;
    }
    return LauncherUpdate(
        version,
        epoch,
        '${data['release_notes'] ?? ''}'.trim(),
        '${data['release_details'] ?? ''}'.trim(),
        manifestVersion);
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

  // main 上的副本可能落后于 Releases，不能按两个来源的响应速度判定最新版。
  static Future<LauncherUpdate?> fetch(
      {List<String> sources = _sources}) async {
    if (sources.isEmpty) return null;
    final primary =
        firstValidFeed([sources.first], parse, const Duration(seconds: 4));
    final backup = firstValidFeed(
        sources.skip(1).toList(), parse, const Duration(seconds: 4));
    final candidates = await Future.wait<LauncherUpdate?>([primary, backup]);
    LauncherUpdate? best;
    for (final candidate in candidates) {
      if (candidate != null &&
          (best == null || candidate.manifestVersion > best.manifestVersion)) {
        best = candidate;
      }
    }
    return best;
  }

  static Future<LauncherUpdate?>? _pending;
  static LauncherUpdate? _recent;
  static final _age = Stopwatch();

  static Future<LauncherUpdate?> _load() async {
    if (_recent != null && _age.elapsed < const Duration(minutes: 1)) {
      return _recent;
    }
    try {
      final result = await (_pending ??= fetch());
      if (result != null) {
        _recent = result;
        _age
          ..reset()
          ..start();
      }
      return result;
    } finally {
      _pending = null;
    }
  }

  static Future<LauncherUpdate?> check(String root, String current) async {
    final (manifest, metadata) = await (
      _load(),
      File(p.join(root, 'package.json')).readAsString(),
    ).wait;
    if (manifest == null) throw const FormatException('无法读取更新清单');
    final epoch = jsonDecode(metadata)['updateEpoch'] as int? ?? 0;
    return manifest.newerThan(current, epoch) ? manifest : null;
  }
}
