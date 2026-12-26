import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'remote_feed.dart';

class ReleasePackage {
  const ReleasePackage(this.name, this.bytes, this.sha256);
  final String name;
  final int bytes;
  final String sha256;

  static Map<String, ReleasePackage> read(Object? raw, String full) {
    if (raw is! Map) return const {};
    final slim = full.endsWith('-setup.exe')
        ? full.replaceFirst('-setup.exe', '-slim.exe')
        : full.replaceFirstMapped(
            RegExp(r'(\.tar\.gz|\.dmg|\.apk)$'), (match) => '-slim${match[0]}');
    final result = <String, ReleasePackage>{};
    for (final entry in {'full': full, 'slim': slim}.entries) {
      final item = raw[entry.key];
      if (item is! Map || item['name'] != entry.value) continue;
      final size = item['bytes'], hash = item['sha256'];
      if (size is int &&
          size > 0 &&
          hash is String &&
          RegExp(r'^[a-f0-9]{64}$').hasMatch(hash)) {
        result[entry.key] = ReleasePackage(entry.value, size, hash);
      }
    }
    return result;
  }
}

enum UpdatePolicy {
  ok,
  warn,
  force,
  kill;

  bool get blocksStart => this == force || this == kill;
}

class LauncherUpdate {
  const LauncherUpdate(this.version, this.epoch, this.notes,
      [this.details = '',
      this.manifestVersion = 0,
      this.runtimeId = '',
      this.platform = 'windows',
      this.asset = '',
      this.packages = const {},
      this._policy = const {}]);
  final Map<String, dynamic> _policy;
  final Map<String, ReleasePackage> packages;
  Future<bool> preferSlim(String root) async {
    if (!packages.containsKey('slim')) return false;
    if (platform == 'docker') return true;
    if (platform != 'linux') return false;
    final bundled = File(p.join(root, 'runtime', 'node'));
    try {
      final executable = await bundled.exists() ? bundled.path : 'node';
      final process = await Process.start(executable, ['-v']);
      final output = process.stdout.transform(utf8.decoder).join();
      final errors = process.stderr.drain<void>();
      final status = await process.exitCode.timeout(const Duration(seconds: 4),
          onTimeout: () {
        process.kill(ProcessSignal.sigkill);
        return -1;
      });
      if (status != 0) return false;
      await errors;
      final major = RegExp(r'^v(\d+)\.').firstMatch((await output).trim())?[1];
      return (int.tryParse(major ?? '') ?? 0) >= 22;
    } catch (_) {
      return false;
    }
  }

  final String runtimeId;
  final String platform;
  final String asset;
  String get releasePage => '$releases/tag/$platform-v$version';
  String get downloadUrl => '$releases/download/$platform-v$version/$asset';
  final String details;
  final String version;
  final int epoch;
  final String notes;
  final int manifestVersion;
  static const releases = 'https://github.com/Banan1cee/whale_girl/releases';
  static const _sources = [
    '$releases/latest/download/release-manifest.json',
    'https://raw.githubusercontent.com/Banan1cee/whale_girl/main/release-manifest.json',
  ];
  static final _version = RegExp(r'^\d{1,9}\.\d{1,9}(?:\.\d{1,9}){0,2}$');

  static LauncherUpdate? parse(String raw) {
    final data = jsonDecode(raw);
    if (data is! Map ||
        (data['platform'] ?? 'windows') != 'windows' ||
        (data['channel'] ?? 'stable') != 'stable') {
      return null;
    }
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
        manifestVersion,
        data['runtime_id'] is String ? data['runtime_id'] as String : '',
        'windows',
        'whale-girl-$version-setup.exe',
        ReleasePackage.read(data['packages'], 'whale-girl-$version-setup.exe'),
        {
          for (final key in const [
            'kill_below',
            'force_versions',
            'force',
            'force_from',
            'force_after_hours',
            'released_at'
          ])
            if (data.containsKey(key)) key: data[key]
        });
  }

  static final _policyVersion =
      RegExp(r'^\d{1,9}\.\d{1,9}\.\d{1,9}(?:\.\d{1,9})?$');

  static int _compare(String a, String b) {
    List<int> parts(String value) => [...value.split('.').map(int.parse), 0, 0];
    final left = parts(a), right = parts(b);
    for (var i = 0; i < 4; i++) {
      if (left[i] != right[i]) return left[i].compareTo(right[i]);
    }
    return 0;
  }

  // 只在当前发布代次内解释强制名单。跨代只提示迁移，不继承事故版本的限制。
  LauncherUpdate? forInstallation(String current, int localEpoch) {
    if (!newerThan(current, localEpoch)) return null;
    if (localEpoch > 0 && epoch != localEpoch) {
      return LauncherUpdate(version, epoch, notes, details, manifestVersion,
          runtimeId, platform, asset, packages);
    }
    return this;
  }

  UpdatePolicy policyFor(String current, {DateTime? now}) {
    if (!_version.hasMatch(current) ||
        !_version.hasMatch(version) ||
        _compare(current, version) >= 0) {
      return UpdatePolicy.ok;
    }
    if (platform != 'windows' ||
        !_policyVersion.hasMatch(current) ||
        !_policyVersion.hasMatch(version)) {
      return UpdatePolicy.warn;
    }
    bool valid(Object? value) =>
        value is String && _policyVersion.hasMatch(value);
    final killBelow = _policy['kill_below'];
    if (killBelow is String &&
        valid(killBelow) &&
        _compare(current, killBelow) < 0) {
      return UpdatePolicy.kill;
    }

    // 空名单或损坏的名单也有优先级，绝不能退回历史的全量强制策略。
    if (_policy.containsKey('force_versions')) {
      final versions = _policy['force_versions'];
      if (versions is! List ||
          versions.length > 256 ||
          !versions.every(valid)) {
        return UpdatePolicy.warn;
      }
      return versions.cast<String>().any((item) => _compare(current, item) == 0)
          ? UpdatePolicy.force
          : UpdatePolicy.warn;
    }
    final force = _policy['force'];
    if (force == true) {
      final from = _policy['force_from'];
      if (from != null &&
          from != '' &&
          (from is! String || !valid(from) || _compare(current, from) < 0)) {
        return UpdatePolicy.warn;
      }
      return UpdatePolicy.force;
    }
    if (force != null) return UpdatePolicy.warn;
    final released = _policy['released_at'];
    final hours =
        double.tryParse((_policy['force_after_hours'] ?? 24).toString());
    final date = released is String ? DateTime.tryParse(released) : null;
    if (date == null || hours == null || !hours.isFinite || hours < 0) {
      return UpdatePolicy.warn;
    }
    return (now ?? DateTime.now()).difference(date).inMilliseconds >=
            hours * Duration.millisecondsPerHour
        ? UpdatePolicy.force
        : UpdatePolicy.warn;
  }

  bool newerThan(String current, int localEpoch) {
    if (!_version.hasMatch(current)) throw const FormatException('版本号无效');
    if (localEpoch > 0 && epoch != localEpoch) {
      return epoch > localEpoch && version != current;
    }
    return _compare(current, version) < 0;
  }

  // main 上的副本可能落后于 Releases，不能按两个来源的响应速度判定最新版。
  static Future<LauncherUpdate?> fetch({
    List<String> sources = _sources,
    String? windowsFeed,
    String releaseBase = releases,
  }) async {
    if (sources.isEmpty) return null;
    final primary =
        firstValidFeed([sources.first], parse, const Duration(seconds: 4));
    final backup = firstValidFeed(
        sources.skip(1).toList(), parse, const Duration(seconds: 4));
    // GitHub 的 latest 可能指向其他平台。并行读取 Windows 目录，
    // 只用它发现版本号，安装包与升级策略仍以主仓库固定标签为准。
    final discovery = windowsFeed == null
        ? null
        : firstValidFeed([windowsFeed], (raw) => fromFeed(raw, 'windows'),
            const Duration(seconds: 4));
    final candidates = await Future.wait<LauncherUpdate?>([primary, backup]);
    LauncherUpdate? best;
    for (final candidate in candidates) {
      if (candidate != null &&
          (best == null || candidate.manifestVersion > best.manifestVersion)) {
        best = candidate;
      }
    }
    final release = await discovery;
    if (release != null &&
        (best == null || release.newerThan(best.version, 0))) {
      final pinned = await firstValidFeed([
        '$releaseBase/download/windows-v${release.version}/release-manifest.json'
      ], parse, const Duration(seconds: 5));
      if (pinned != null &&
          pinned.version == release.version &&
          (best == null || pinned.manifestVersion > best.manifestVersion)) {
        return pinned;
      }
    }
    return best;
  }

  static String get currentPlatform {
    if (Platform.isWindows) return 'windows';
    if (Platform.isMacOS) return 'macos';
    if (Platform.isAndroid) return 'android';
    if (Platform.isLinux) {
      return Platform.environment['WHALE_PLATFORM'] == 'docker' ||
              File('/.dockerenv').existsSync()
          ? 'docker'
          : 'linux';
    }
    throw UnsupportedError('暂不支持此系统');
  }

  static LauncherUpdate? fromFeed(String raw, String platform) {
    final data = jsonDecode(raw);
    if (data is! Map || data['platform'] != platform) return null;
    final version = data['latest'];
    if (version is! String ||
        !_version.hasMatch(version) ||
        data['tag'] != '$platform-v$version' ||
        data['files'] is! List) {
      return null;
    }
    final asset = switch (platform) {
      'windows' => 'whale-girl-$version-setup.exe',
      'linux' => 'whale-linux-desktop-$version.tar.gz',
      'docker' => 'whale-docker-$version.tar.gz',
      'macos' => 'whale-macos-$version.dmg',
      'android' => 'whale-android-$version.apk',
      _ => '',
    };
    if (asset.isEmpty || !(data['files'] as List).contains(asset)) return null;
    return LauncherUpdate(
        version,
        0,
        data['release_notes']?.toString() ?? '',
        data['release_details']?.toString() ?? '',
        0,
        '',
        platform,
        asset,
        ReleasePackage.read(data['packages'], asset));
  }

  static Future<LauncherUpdate?> _platformRelease() async {
    final platform = currentPlatform;
    const base = 'https://wgirl.zyyc.cc/updates';
    if (platform == 'windows') {
      return await fetch(windowsFeed: '$base/windows.json') ??
          (throw const FormatException('无法读取当前平台更新清单'));
    }
    final raw = await firstValidFeed(
        ['$base/${platform == 'linux' ? 'linux-desktop' : platform}.json'],
        (raw) => raw,
        const Duration(seconds: 4));
    if (raw != null) {
      try {
        final data = jsonDecode(raw);
        if (data is Map &&
            data['platform'] == platform &&
            data.containsKey('latest') &&
            data['latest'] == null) {
          return null;
        }
        final release = fromFeed(raw, platform);
        if (release != null) return release;
      } on FormatException {
        // 部署期间可能收到 HTML，按清单不可用处理。
      }
    }
    throw const FormatException('无法读取当前平台更新清单');
  }

  static Future<LauncherUpdate?>? _pending;
  static LauncherUpdate? _recent;
  static final _age = Stopwatch();

  static Future<LauncherUpdate?> _load() async {
    if (_recent != null && _age.elapsed < const Duration(minutes: 1)) {
      return _recent;
    }
    try {
      final result = await (_pending ??= _platformRelease());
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
    if (manifest == null) return null;
    final epoch = jsonDecode(metadata)['updateEpoch'] as int? ?? 0;
    return manifest.forInstallation(current, epoch);
  }
}
