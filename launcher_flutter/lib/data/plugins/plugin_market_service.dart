import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../theme/launcher_executable_theme.dart';
import '../theme/launcher_theme_package.dart';
import '../theme/theme_web_assets.dart';
import 'plugin_market_category.dart';
import 'plugin_settings_validation.dart';
import 'official_plugin_records.dart';

part 'legacy_plugin_upgrade.dart';
part 'local_theme_import.dart';
part 'plugin_installations.dart';
part 'plugin_permissions.g.dart';

const String pluginCatalogUrl =
    'https://raw.githubusercontent.com/Muzi0336/WG-plugins/main/index-v5.json';

const int pluginCatalogLimit = 256 * 1024;
const int pluginPackageLimit = 16 * 1024 * 1024;
const int pluginManifestLimit = 32 * 1024;
const int pluginThemeLimit = 64 * 1024;
const int pluginWasmLimit = 512 * 1024;
const int pluginNodeLimit = 8 * 1024 * 1024;
const int pluginSettingsLimit = 64 * 1024;
const int pluginMaxInstalled = 16;
// Mirrors registry.themes.packageSchema.fullLayout.minAppVersion.
const String pluginFullThemeMinAppVersion = '4.9.0';
// Mirrors src/services/pluginProtocol.js: x.y.z or x.y.z.w, each part at most
// 2147483647. The launcher validates before install/update/enable so a package
// the kernel would refuse is rejected in the UI with a readable message.
const int pluginVersionPartMax = 2147483647;
const int pluginHostAppEpoch = 1;
const Map<int, String> pluginAppVersionFloors = <int, String>{
  1: '4.1.2',
  2: '1.0.0',
};
// CHANGELOG 4.5: these two calls are independently authorized. The WPF
// reference excluded them from the implicit grant used by non-UI callers, while
// still allowing an explicit per-call selection. Keep that boundary: they are
// never granted automatically, only when the user checks them or an explicit
// approvedCalls list includes them.
const Set<String> pluginIndependentlyApprovedCalls = <String>{
  'message.sendImage@1',
  'message.sendCover@1',
};

final _grantEpoch = RegExp(
    r'^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$',
    caseSensitive: false);

String _textValue(Object? value) => value is String ? value.trim() : '';

bool _isSha256Hex(String value) => RegExp(r'^[0-9a-f]{64}$').hasMatch(value);

class PluginMarketException implements Exception {
  const PluginMarketException(this.message, {this.code});

  final String message;
  final String? code;

  @override
  String toString() => message;
}

List<int>? parsePluginVersion(String value) {
  if (!RegExp(r'^\d+(?:\.\d+){2,3}$').hasMatch(value)) return null;
  final parts = <int>[];
  for (final text in value.split('.')) {
    final part = int.tryParse(text);
    if (part == null || part < 0 || part > pluginVersionPartMax) return null;
    parts.add(part);
  }
  return List<int>.unmodifiable(parts);
}

int? _compareParsedVersions(List<int> a, List<int> b) {
  final length = max(a.length, b.length);
  for (var index = 0; index < length; index++) {
    final av = index < a.length ? a[index] : 0;
    final bv = index < b.length ? b[index] : 0;
    if (av != bv) return av.compareTo(bv);
  }
  return 0;
}

int? comparePluginVersionsStrict(String left, String right) {
  final a = parsePluginVersion(left);
  final b = parsePluginVersion(right);
  if (a == null || b == null) return null;
  return _compareParsedVersions(a, b);
}

bool _meetsVersionFloor(String value, int epoch) {
  final floor = pluginAppVersionFloors[epoch];
  if (floor == null) return false;
  final compared = comparePluginVersionsStrict(value, floor);
  return compared != null && compared >= 0;
}

int _compareNumericVersions(String left, String right) {
  final strict = comparePluginVersionsStrict(left, right);
  if (strict != null) return strict;
  List<int> parts(String value) => value
      .split(RegExp(r'[-+]'))
      .first
      .split('.')
      .map((part) => int.tryParse(part) ?? 0)
      .toList(growable: false);
  final a = parts(left);
  final b = parts(right);
  for (var index = 0; index < max(a.length, b.length); index++) {
    final av = index < a.length ? a[index] : 0;
    final bv = index < b.length ? b[index] : 0;
    if (av != bv) return av.compareTo(bv);
  }
  return 0;
}

class PluginAppCompatibilityRange {
  const PluginAppCompatibilityRange({
    required this.appEpoch,
    required this.minAppVersion,
    this.maxAppVersion,
  });

  final int appEpoch;
  final String minAppVersion;
  final String? maxAppVersion;
}

class PluginManifest {
  const PluginManifest({
    required this.raw,
    required this.id,
    required this.name,
    required this.author,
    required this.version,
    required this.level,
    required this.entry,
    required this.runtime,
    required this.provides,
    required this.calls,
    required this.dataAccess,
    required this.settingsSchema,
    required this.minAppVersion,
    required this.maxAppVersion,
    required this.appEpoch,
    required this.appCompatibility,
    required this.description,
  });

  final Map<String, dynamic> raw;
  final String id;
  final String name;
  final String author;
  final String version;
  final int? level;
  final String entry;
  final String runtime;
  final Map<String, dynamic> provides;
  final List<String> calls;
  final List<String> dataAccess;
  final Map<String, dynamic>? settingsSchema;
  final String minAppVersion;
  final String? maxAppVersion;
  final int appEpoch;
  final List<PluginAppCompatibilityRange>? appCompatibility;
  final String description;

  bool get requiresFullAccess => level == 4;
  bool get hasNetworkAgent =>
      level == 4 && provides.containsKey('agent.tool@1');

  // 旧市场协议仍要求包声明此字段。清单原件参与签名和摘要校验，
  // 只对作者设置表单做投影，避免影响同名的普通插件设置。
  static const _agentFlag = 'allowAgentQueries';
  bool get _hasAgentFlag {
    final fields = settingsSchema?['properties'];
    return hasNetworkAgent && fields is Map && fields.containsKey(_agentFlag);
  }

  Map<String, dynamic>? get editableSettingsSchema {
    final schema = settingsSchema;
    if (schema == null || !_hasAgentFlag) return schema;
    final required = schema['required'];
    return {
      ...schema,
      'properties': Map<String, dynamic>.from(schema['properties'] as Map)
        ..remove(_agentFlag),
      if (required is List)
        'required': required.where((k) => k != _agentFlag).toList(),
    };
  }

  Map<String, dynamic> editableSettings(Map<String, dynamic> value) {
    if (!_hasAgentFlag) return value;
    return Map<String, dynamic>.from(value)..remove(_agentFlag);
  }

  Map<String, dynamic> _storedSettings(Map<String, dynamic> value) {
    final settings = editableSettings(value);
    final required = settingsSchema?['required'];
    if (_hasAgentFlag && required is List && required.contains(_agentFlag)) {
      settings[_agentFlag] = true;
    }
    return settings;
  }

  bool get requiresChatAccess => requiresChatAccessFor(provides.keys);

  // The kernel checks the approved hooks, not every hook in the manifest.
  bool requiresChatAccessFor(Iterable<String> providers) =>
      level == 3 && providers.any(_chatDataProviders.contains);

  Iterable<String> get availableCalls =>
      calls.where((call) => !pluginDisabledCalls.contains(call));
  Iterable<String> get defaultCalls => availableCalls
      .where((call) => !pluginIndependentlyApprovedCalls.contains(call));
  bool get isTheme => raw['kind'] == 'theme';

  bool get isExecutableTheme => isTheme;

  String get levelLabel => isTheme
      ? '主题'
      : switch (level) {
          1 => '受限 Wasm',
          2 => '受限 Wasm 工具',
          3 => '聊天 Wasm',
          4 => 'Node 完整权限',
          _ => '未知等级',
        };

  static PluginManifest parse(Object? value) {
    if (value is! Map) {
      throw const PluginMarketException('插件清单必须是 JSON 对象。');
    }
    final raw = Map<String, dynamic>.from(value);
    final id = _text(raw['id']);
    final name = _text(raw['name']);
    final author = _text(raw['author']);
    final versionValue = raw['version'];
    final version = versionValue is String ? versionValue : '';
    final format = _text(raw['format']);
    final entry = _text(raw['entry']);
    final runtime = _text(raw['runtime']);
    final minValue = raw['minAppVersion'];
    final minAppVersion = minValue is String ? minValue : '';
    final description = _text(raw['description']);
    final isTheme = raw['kind'] == 'theme';
    final levelValue = raw['level'];
    final int? level = isTheme ? null : (levelValue is int ? levelValue : -1);
    if (!RegExp(r'^[a-z][a-z0-9-]{0,47}$').hasMatch(id)) {
      throw const PluginMarketException('插件 ID 无效。');
    }
    if (parsePluginVersion(version) == null) {
      throw const PluginMarketException(
        '插件版本号无效；版本必须是 x.y.z 或 x.y.z.w，每段为 0–2147483647 的整数。',
        code: 'manifest_version_invalid',
      );
    }
    if (format != 'whale-plugin/1') {
      throw const PluginMarketException('插件格式必须为 whale-plugin/1。');
    }
    if (isTheme && raw.containsKey('level')) {
      throw const PluginMarketException('主题清单不得包含插件等级。');
    }
    if (!isTheme && raw.containsKey('kind')) {
      throw const PluginMarketException('普通插件不得声明 kind。');
    }
    if (!isTheme && (level == null || level < 1 || level > 4)) {
      throw const PluginMarketException('插件等级无效；主题请使用 kind=theme。');
    }
    final allowedRuntimeEntries = isTheme
        ? const <String, String>{'theme-runtime': 'theme.json'}
        : switch (level) {
            1 => const <String, String>{
                'wasm-restricted': 'plugin.wasm',
              },
            2 || 3 => const <String, String>{
                'wasm-restricted': 'plugin.wasm',
              },
            4 => const <String, String>{
                'node-full': 'plugin.js',
              },
            _ => const <String, String>{},
          };
    if (allowedRuntimeEntries[runtime] != entry) {
      throw PluginMarketException(
        '等级 $level 的 runtime/entry 组合无效：$runtime / $entry。',
      );
    }
    if (name.isEmpty ||
        name.length > 80 ||
        author.isEmpty ||
        author.length > 80) {
      throw const PluginMarketException('插件名称或作者无效。');
    }
    if (parsePluginVersion(minAppVersion) == null) {
      throw const PluginMarketException(
        'minAppVersion 无效；版本必须是 x.y.z 或 x.y.z.w，每段为 0–2147483647 的整数。',
        code: 'manifest_version_invalid',
      );
    }
    if (isTheme && _compareNumericVersions(minAppVersion, '4.5.0') < 0) {
      throw const PluginMarketException('独立主题要求鲸鲸 4.5.0 或更新版本。');
    }
    final int appEpoch;
    if (raw.containsKey('appEpoch')) {
      final epochValue = raw['appEpoch'];
      if (epochValue is! int || (epochValue != 1 && epochValue != 2)) {
        throw const PluginMarketException(
          'appEpoch 无效；只能是 1（4.x 契约代次）或 2（1.x 契约代次）。',
          code: 'manifest_app_epoch_invalid',
        );
      }
      appEpoch = epochValue;
    } else {
      appEpoch = 1;
    }
    String? maxAppVersion;
    if (raw.containsKey('maxAppVersion')) {
      final maxValue = raw['maxAppVersion'];
      if (maxValue is! String ||
          parsePluginVersion(maxValue) == null) {
        throw const PluginMarketException(
          'maxAppVersion 无效；版本必须是 x.y.z 或 x.y.z.w，每段为 0–2147483647 的整数。',
          code: 'manifest_version_invalid',
        );
      }
      final compared = comparePluginVersionsStrict(maxValue, minAppVersion);
      if (compared == null) {
        throw const PluginMarketException(
          'maxAppVersion 无法与 minAppVersion 比较。',
          code: 'manifest_version_invalid',
        );
      }
      if (compared < 0) {
        throw const PluginMarketException(
          'maxAppVersion 不能低于 minAppVersion。',
          code: 'manifest_app_range_invalid',
        );
      }
      maxAppVersion = maxValue;
    }
    List<PluginAppCompatibilityRange>? appCompatibility;
    if (raw.containsKey('appCompatibility')) {
      final value = raw['appCompatibility'];
      if (value is! List || value.isEmpty || value.length > 2) {
        throw const PluginMarketException(
          'appCompatibility 无效；必须是 1–2 段兼容区间的数组。',
          code: 'manifest_app_compatibility_invalid',
        );
      }
      final ranges = <PluginAppCompatibilityRange>[];
      final epochs = <int>{};
      for (final item in value) {
        if (item is! Map) {
          throw const PluginMarketException(
            'appCompatibility 的每一项都必须是只含 appEpoch、minAppVersion、maxAppVersion 的对象。',
            code: 'manifest_app_compatibility_invalid',
          );
        }
        final keys = item.keys.toList(growable: false);
        if (keys.any((key) =>
                key is! String ||
                (key != 'appEpoch' &&
                    key != 'minAppVersion' &&
                    key != 'maxAppVersion')) ||
            !item.containsKey('appEpoch') ||
            !item.containsKey('minAppVersion')) {
          throw const PluginMarketException(
            'appCompatibility 的每一项都必须是只含 appEpoch、minAppVersion、maxAppVersion 的对象。',
            code: 'manifest_app_compatibility_invalid',
          );
        }
        final rangeEpoch = item['appEpoch'];
        final rangeMin = item['minAppVersion'];
        if (rangeEpoch is! int ||
            (rangeEpoch != 1 && rangeEpoch != 2) ||
            !epochs.add(rangeEpoch) ||
            rangeMin is! String ||
            parsePluginVersion(rangeMin) == null ||
            !_meetsVersionFloor(rangeMin, rangeEpoch)) {
          throw PluginMarketException(
            'appCompatibility 区间无效：代次只能是 1 或 2 且每代最多一段，'
            'minAppVersion 必须是有效版本并满足代次下限'
            '（代次 1 不低于 4.1.2，代次 2 不低于 1.0.0）。',
            code: 'manifest_app_compatibility_invalid',
          );
        }
        String? rangeMax;
        if (item.containsKey('maxAppVersion')) {
          final rawMax = item['maxAppVersion'];
          if (rawMax is! String) {
            throw const PluginMarketException(
              'appCompatibility 区间的 maxAppVersion 必须是有效版本。',
              code: 'manifest_app_compatibility_invalid',
            );
          }
          final compared = comparePluginVersionsStrict(rawMax, rangeMin);
          if (compared == null || compared < 0) {
            throw const PluginMarketException(
              'appCompatibility 区间的 maxAppVersion 无效或低于 minAppVersion。',
              code: 'manifest_app_compatibility_invalid',
            );
          }
          rangeMax = rawMax;
        }
        ranges.add(PluginAppCompatibilityRange(
          appEpoch: rangeEpoch,
          minAppVersion: rangeMin,
          maxAppVersion: rangeMax,
        ));
      }
      appCompatibility = List<PluginAppCompatibilityRange>.unmodifiable(ranges);
    } else if (!_meetsVersionFloor(minAppVersion, appEpoch)) {
      throw PluginMarketException(
        'minAppVersion 过低：代次 $appEpoch 最低支持 ${pluginAppVersionFloors[appEpoch]}。',
        code: 'manifest_version_invalid',
      );
    }
    if (isTheme &&
        const <String>{
          'provides',
          'calls',
          'dataAccess',
          'settingsSchema',
          'agentTools',
          'compat',
          'executionTimeoutMs',
        }.any(raw.containsKey)) {
      throw const PluginMarketException('主题不得声明插件权限或执行设置。');
    }
    final provides = isTheme
        ? const <String, dynamic>{}
        : _stringMap(raw['provides'], 'provides');
    final calls =
        isTheme ? const <String>[] : _stringList(raw['calls'], 'calls');
    final dataAccess = raw.containsKey('dataAccess')
        ? _stringList(raw['dataAccess'], 'dataAccess')
        : const <String>[];
    if (level != null) {
      if (provides.isEmpty) {
        throw const PluginMarketException('插件至少需要声明一个扩展点。');
      }
      for (final provider in provides.entries) {
        _validateProvider(
            level, provider.key, provider.value as Map<String, dynamic>);
      }
      if (!calls.every(_callsByLevel[level]!.contains)) {
        throw PluginMarketException('$level 级插件声明了不可用的宿主调用。');
      }
      if (raw.containsKey('dataAccess') &&
          (!provides.keys.any(_chatDataProviders.contains) ||
              !dataAccess.every(_dataAccessByLevel[level]!.contains))) {
        throw const PluginMarketException('扩展点与额外数据访问权限不匹配。');
      }
      final timeout = raw['executionTimeoutMs'];
      if (raw.containsKey('executionTimeoutMs') &&
          (timeout is! int ||
              timeout < _pluginMinTimeout ||
              timeout > _pluginMaxTimeout)) {
        throw const PluginMarketException('executionTimeoutMs 超出允许范围。');
      }
    }
    Map<String, dynamic>? settingsSchema;
    if (raw.containsKey('settingsSchema')) {
      final schema = raw['settingsSchema'];
      if (schema is! Map) {
        throw const PluginMarketException('settingsSchema 必须是 JSON 对象。');
      }
      settingsSchema = Map<String, dynamic>.from(schema);
    }
    return PluginManifest(
      raw: raw,
      id: id,
      name: name,
      author: author,
      version: version,
      level: level,
      entry: entry,
      runtime: runtime,
      provides: provides,
      calls: calls,
      dataAccess: dataAccess,
      settingsSchema: settingsSchema,
      minAppVersion: minAppVersion,
      maxAppVersion: maxAppVersion,
      appEpoch: appEpoch,
      appCompatibility: appCompatibility,
      description: description,
    );
  }

  String _describeCompatibilityRange(PluginAppCompatibilityRange range) =>
      range.maxAppVersion == null
          ? '代次 ${range.appEpoch} ≥ ${range.minAppVersion}'
          : '代次 ${range.appEpoch} ${range.minAppVersion}–${range.maxAppVersion}';

  /// Mirrors validateAppVersion() in src/services/pluginProtocol.js.
  /// Returns a readable Chinese reason, or null when the host is compatible.
  String? hostCompatibilityError(
    String? appVersion, {
    int appEpoch = pluginHostAppEpoch,
  }) {
    final host = appVersion ?? '';
    final hostParts = parsePluginVersion(host);
    if (hostParts == null) {
      return '无法确定当前鲸鲸版本（${host.isEmpty ? '未知' : host}），不能校验插件兼容性。';
    }
    bool atLeast(String value) {
      final other = parsePluginVersion(value);
      return other != null && _compareParsedVersions(hostParts, other)! >= 0;
    }

    bool atMost(String value) {
      final other = parsePluginVersion(value);
      return other != null && _compareParsedVersions(hostParts, other)! <= 0;
    }

    final ranges = appCompatibility;
    if (ranges != null) {
      final matched = ranges.any((range) =>
          range.appEpoch == appEpoch &&
          atLeast(range.minAppVersion) &&
          (range.maxAppVersion == null || atMost(range.maxAppVersion!)));
      if (matched) return null;
      final summary = ranges.map(_describeCompatibilityRange).join('；');
      return '此插件仅兼容鲸鲸 $summary，当前客户端为代次 $appEpoch、版本 $host，不兼容。';
    }
    if (appEpoch != this.appEpoch) {
      return '此插件面向鲸鲸契约代次 ${this.appEpoch}，当前客户端为代次 $appEpoch，不兼容。';
    }
    if (!atLeast(minAppVersion)) {
      return '此插件要求鲸鲸版本不低于 $minAppVersion，当前版本 $host 过低，不兼容。';
    }
    if (maxAppVersion != null && !atMost(maxAppVersion!)) {
      return '此插件最高支持鲸鲸版本 $maxAppVersion，当前版本 $host 过高，不兼容。';
    }
    return null;
  }

  bool isHostCompatible(
    String? appVersion, {
    int appEpoch = pluginHostAppEpoch,
  }) =>
      hostCompatibilityError(appVersion, appEpoch: appEpoch) == null;

  void ensureHostCompatible(
    String? appVersion, {
    int appEpoch = pluginHostAppEpoch,
  }) {
    final error = hostCompatibilityError(appVersion, appEpoch: appEpoch);
    if (error != null) {
      throw PluginMarketException(error, code: 'app_version_incompatible');
    }
  }

  Map<String, dynamic> toJson() => Map<String, dynamic>.from(raw);

  static String _text(Object? value) => value is String ? value.trim() : '';

  static void _validateProvider(
      int level, String name, Map<String, dynamic> descriptor) {
    final rule = _providerRules[name];
    if (rule == null || !_providersByLevel[level]!.contains(name)) {
      throw PluginMarketException('$level 级插件不能使用扩展点 $name。');
    }
    final interval = rule.interval;
    final priority = rule.priority;
    bool within(Object? value, (int, int) range) =>
        value is int && value >= range.$1 && value <= range.$2;
    final fields = {
      'mode',
      'scope',
      if (interval != null) 'intervalSeconds',
      if (priority != null && descriptor['mode'] == 'route') 'priority',
    };
    if (!descriptor.keys.every(fields.contains) ||
        !rule.modes.contains(descriptor['mode']) ||
        !rule.scopes.contains(descriptor['scope']) ||
        (interval != null && !within(descriptor['intervalSeconds'], interval)) ||
        (priority != null && descriptor.containsKey('priority') &&
            !within(descriptor['priority'], priority))) {
      throw PluginMarketException('扩展点 $name 的声明无效。');
    }
  }

  static Map<String, dynamic> _stringMap(Object? value, String field) {
    if (value is! Map) {
      throw PluginMarketException('$field 必须是 JSON 对象。');
    }
    final output = <String, dynamic>{};
    for (final entry in value.entries) {
      if (entry.key is! String || entry.value is! Map) {
        throw PluginMarketException('$field 的键和值格式无效。');
      }
      output[entry.key as String] = Map<String, dynamic>.from(
        entry.value as Map,
      );
    }
    return output;
  }

  static List<String> _stringList(Object? value, String field) {
    if (value is! List) {
      throw PluginMarketException('$field 必须是 JSON 数组。');
    }
    final result = <String>[];
    for (final item in value) {
      if (item is! String || item.trim().isEmpty || result.contains(item)) {
        throw PluginMarketException('$field 必须是不重复的非空字符串数组。');
      }
      result.add(item);
    }
    return List<String>.unmodifiable(result);
  }
}

class PluginDisplayAsset {
  const PluginDisplayAsset({
    required this.path,
    required this.sha256,
    required this.bytes,
  });

  final String path;
  final String sha256;
  final int bytes;

  factory PluginDisplayAsset.fromJson(Object? value) {
    final map = value is Map ? value : const <String, Object?>{};
    return PluginDisplayAsset(
      path: map['path'] is String ? map['path'] as String : '',
      sha256: map['sha256'] is String ? map['sha256'] as String : '',
      bytes: map['bytes'] is num ? (map['bytes'] as num).toInt() : 0,
    );
  }
}

class PluginCatalogEntry {
  const PluginCatalogEntry({
    required this.manifest,
    required this.manifestSha256,
    required this.packagePath,
    required this.downloadUrl,
    required this.packageSha256,
    required this.packageBytes,
    required this.updatedAt,
    required this.readme,
    required this.discussionIssue,
    this.images = const [],
    this.marketCategory,
  });

  final PluginManifest manifest;
  final String manifestSha256;
  final String packagePath;
  final String downloadUrl;
  final String packageSha256;
  final int packageBytes;
  final String updatedAt;
  final PluginDisplayAsset? readme;
  final int discussionIssue;
  final List<PluginDisplayAsset> images;
  final PluginMarketCategory? marketCategory;

  String get id => manifest.id;
  String get name => manifest.name;
  String get author => manifest.author;
  String get version => manifest.version;
  int? get level => manifest.level;

  bool get isOfficial {
    for (final record in officialPluginRecords) {
      if (record['id'] != id ||
          record['version'] != version ||
          record['manifestSha256'] != manifestSha256 ||
          record['packageSha256'] != packageSha256) {
        continue;
      }
      final canonical = jsonEncode(manifest.raw).replaceAllMapped(
          RegExp(r"[^\x20-\x7e]|[<>&'+`]"),
          (match) => match[0]!
              .codeUnits
              .map((unit) =>
                  '\\u${unit.toRadixString(16).toUpperCase().padLeft(4, '0')}')
              .join());
      return sha256.convert(utf8.encode(canonical)).toString() ==
          record['catalogSha256'];
    }
    return false;
  }

  static PluginCatalogEntry? tryParse(Object? value) {
    if (value is! Map) return null;
    try {
      final entry = Map<String, dynamic>.from(value);
      final manifest = PluginManifest.parse(entry['manifest']);
      final package = entry['package'];
      if (package is! Map) return null;
      final packageMap = Map<String, dynamic>.from(package);
      final packagePath = _textValue(packageMap['path']);
      final downloadUrl = _textValue(packageMap['download']);
      final sha256 = _textValue(packageMap['sha256']).toLowerCase();
      final bytesValue = packageMap['bytes'];
      final bytes = bytesValue is num ? bytesValue.toInt() : 0;
      if (packagePath != 'packages/${manifest.id}-${manifest.version}.zip') {
        return null;
      }
      if (!_isSha256Hex(sha256) || bytes <= 0 || bytes > pluginPackageLimit) {
        return null;
      }
      final uri = Uri.tryParse(downloadUrl);
      if (uri == null ||
          uri.scheme != 'https' ||
          !uri.hasAuthority ||
          uri.userInfo.isNotEmpty) {
        return null;
      }
      final display = entry['display'];
      final displayMap = display is Map
          ? Map<String, dynamic>.from(display)
          : <String, dynamic>{};
      final readmeValue = displayMap['readme'];
      PluginDisplayAsset? readme;
      if (readmeValue is Map) {
        final asset = PluginDisplayAsset.fromJson(readmeValue);
        if (asset.path.startsWith('plugins/') &&
            asset.path.endsWith('.md') &&
            !asset.path.contains('..') &&
            !asset.path.contains('\\') &&
            _isSha256Hex(asset.sha256) &&
            asset.bytes > 0 &&
            asset.bytes <= pluginSettingsLimit) {
          readme = asset;
        }
      }
      final issueValue = entry['DiscussionIssue'];
      return PluginCatalogEntry(
        manifest: manifest,
        manifestSha256: _textValue(entry['manifestSha256']).toLowerCase(),
        packagePath: packagePath,
        downloadUrl: downloadUrl,
        packageSha256: sha256,
        packageBytes: bytes,
        updatedAt: _textValue(displayMap['updatedAt']),
        marketCategory: manifest.isTheme
            ? null
            : PluginMarketCategory.parse(displayMap['category']),
        readme: readme,
        images: displayMap['images'] is List
            ? (displayMap['images'] as List)
                .map(PluginDisplayAsset.fromJson)
                .where((asset) =>
                    asset.path.startsWith('plugins/${manifest.id}/') &&
                    !asset.path.contains('..') &&
                    !asset.path.contains('\\') &&
                    RegExp(r'\.(png|jpe?g|gif)$', caseSensitive: false)
                        .hasMatch(asset.path) &&
                    _isSha256Hex(asset.sha256) &&
                    asset.bytes > 0 &&
                    asset.bytes <= 2 * 1024 * 1024)
                .take(8)
                .toList()
            : const [],
        discussionIssue: issueValue is num ? issueValue.toInt() : 0,
      );
    } catch (_) {
      return null;
    }
  }
}

class PluginPackageBundle {
  const PluginPackageBundle({
    required this.archiveBytes,
    required this.manifestBytes,
    required this.entryBytes,
    required this.manifest,
    required this.packageSha256,
    required this.manifestSha256,
    required this.entrySha256,
    this.files = const <String, Uint8List>{},
    this.theme,
  });

  final Uint8List archiveBytes;
  final Uint8List manifestBytes;
  final Uint8List entryBytes;
  final PluginManifest manifest;
  final String packageSha256;
  final String manifestSha256;
  final String entrySha256;
  final Map<String, Uint8List> files;
  final LauncherThemePackage? theme;
}

class InstalledPlugin {
  const InstalledPlugin({
    required this.manifest,
    required this.bundle,
    required this.enabled,
    required this.installDirectory,
    this.preparedTheme,
  });

  final PluginManifest manifest;
  final PluginPackageBundle bundle;
  final bool enabled;
  final String installDirectory;
  final LauncherExecutableTheme? preparedTheme;

  String get id => manifest.id;

  InstalledPlugin _withEnabled(bool value) => InstalledPlugin(
      manifest: manifest,
      bundle: bundle,
      enabled: value,
      installDirectory: installDirectory);
}

class PluginInstallPermissions {
  const PluginInstallPermissions({
    this.fullAccessApproved = false,
    this.chatAccessApproved = false,
    this.approvedProviders,
    this.approvedCalls,
    this.approvedDataAccess,
  });

  final bool fullAccessApproved;
  final bool chatAccessApproved;

  /// Null preserves the service's legacy default for non-UI callers; an empty
  /// list is an explicit choice to grant none of that permission category.
  final List<String>? approvedProviders;
  final List<String>? approvedCalls;
  final List<String>? approvedDataAccess;
}

class PersonaCatalogEntry {
  const PersonaCatalogEntry({required this.raw});
  final Map<String, dynamic> raw;
  String get id => raw['Id'] as String;
  String get name => raw['Name'] as String;
  String get version => raw['Version'] as String;
  String get author => raw['Author'] as String;
  String get description => raw['Description'] as String? ?? '';
  static PersonaCatalogEntry? parse(Object? value) {
    if (value is! Map) return null;
    final raw = Map<String, dynamic>.from(value);
    if (raw['Api'] != 1 ||
        raw['Kind'] != 'persona' ||
        raw['Id'] is! String ||
        !RegExp(r'^[a-z][a-z0-9-]{0,47}$').hasMatch(raw['Id'] as String) ||
        raw['Name'] is! String ||
        raw['Author'] is! String ||
        raw['Version'] is! String ||
        !RegExp(r'^\d+\.\d+\.\d+(\.\d+)?$')
            .hasMatch(raw['Version'] as String) ||
        raw['Sha256'] is! String ||
        !_isSha256Hex((raw['Sha256'] as String).toLowerCase())) {
      return null;
    }
    return PersonaCatalogEntry(raw: raw);
  }
}

class MarketFavorite {
  const MarketFavorite(this.count, this.favorited);
  final int count;
  final bool favorited;
}

class PluginMarketService {
  PluginMarketService({
    required this.rootDirectory,
    String? dataDirectory,
    this.catalogUrl = pluginCatalogUrl,
    http.Client? client,
    String? hostVersion,
    this.hostEpoch = pluginHostAppEpoch,
  })  : dataDirectory = dataDirectory ?? p.join(rootDirectory, 'data'),
        _configuredHostVersion = hostVersion,
        _client = client ?? http.Client();

  final String rootDirectory;
  final String dataDirectory;
  final String catalogUrl;
  final int hostEpoch;
  final String? _configuredHostVersion;
  final http.Client _client;
  final _installations = _Installations();

  Stream<PluginInstallationChange> get installationChanges =>
      _installations._changes.stream;
  int get installationRevision => _installations.revision;
  int revisionOf(String id) => _installations._revisions[id] ?? 0;

  Future<List<InstalledPlugin>> installedSnapshot() =>
      _installations.snapshot(listInstalled);

  bool get watchingInstallations => _installations.watcher?.active ?? false;

  /// 不支持目录通知的文件系统仍可手动刷新，应用内安装事件不依赖文件监听。
  Future<void> watchInstallations() async {
    if (_installations._changes.isClosed || _installations.watcher != null) {
      return;
    }
    try {
      final roots = await _installations.exclusive(_installedRoots);
      if (_installations._changes.isClosed || _installations.watcher != null) {
        return;
      }
      final watcher = _InstallationWatcher(roots, _installations);
      _installations.watcher = watcher;
      await watcher.start();
    } on FileSystemException {
      return;
    } on UnsupportedError {
      return;
    } on PluginMarketException {
      return;
    }
  }

  final Map<String, Future<Uint8List>> _displayRequests = {};
  String? _resolvedHostVersion;
  bool _hostVersionLoaded = false;
  String? _pluginsRoot;
  bool _pluginsRootResolved = false;
  Future<void>? _pluginsRootFuture;
  Future<List<PluginCatalogEntry>>? _catalogFuture;
  Future<List<PersonaCatalogEntry>>? _personaCatalogFuture;
  List<PluginCatalogEntry>? _catalogMemory;
  DateTime? _catalogMemoryAt;
  List<PersonaCatalogEntry>? _personaCatalogMemory;
  DateTime? _personaCatalogMemoryAt;

  String get preferredPluginsRoot => p.join(dataDirectory, 'plugins');

  String get pluginsRoot => _pluginsRoot ?? preferredPluginsRoot;
  String get _catalogCachePath => p.join(pluginsRoot, 'market-index-v5.json');

  /// Current desktop app version, read from the same package.json that the
  /// launcher UI displays. Callers/tests may override it explicitly. An empty
  /// value means no package.json was available (plain unit-test temp dirs);
  /// real launcher flows always pass or have the version.
  String get hostVersion {
    final configured = _configuredHostVersion;
    if (configured != null) return configured.trim();
    if (!_hostVersionLoaded) {
      _hostVersionLoaded = true;
      _resolvedHostVersion = _readHostVersionFromPackage();
    }
    return _resolvedHostVersion ?? '';
  }

  String _readHostVersionFromPackage() {
    try {
      final decoded = jsonDecode(
        File(p.join(rootDirectory, 'package.json')).readAsStringSync(),
      );
      if (decoded is! Map<String, dynamic>) return '';
      final version = decoded['version'];
      if (version is! String) return '';
      final text = version.trim();
      // Same format as launcher_version.dart.
      return RegExp(r'^\d+\.\d+(?:\.\d+){0,2}$').hasMatch(text) ? text : '';
    } catch (_) {
      return '';
    }
  }

  void _ensureHostCompatible(PluginManifest manifest, {String? hostVersion}) {
    final explicit = hostVersion != null;
    final effective = (hostVersion ?? this.hostVersion).trim();
    if (effective.isEmpty && !explicit) return;
    manifest.ensureHostCompatible(effective, appEpoch: hostEpoch);
  }

  Future<List<LegacyInstalledPlugin>> listLegacyInstalled() =>
      _listLegacyInstalled();

  static const favoritesUrl =
      'https://whalegirl-market-favorites.chrisgao0312.workers.dev/api/favorites';

  Future<String>? _favoriteKeyFuture;
  Future<String> _favoriteKey() =>
      _favoriteKeyFuture ??= _readFavoriteKey().catchError((Object error) {
        _favoriteKeyFuture = null;
        throw error;
      });

  Future<String> _readFavoriteKey() async {
    await _ensurePluginsRoot();
    final file = File(p.join(pluginsRoot, 'market-favorites.key'));
    if (FileSystemEntity.isLinkSync(file.path)) {
      throw const PluginMarketException('收藏凭据不能是链接');
    }
    if (!await file.exists()) {
      final random = Random.secure();
      final key = List.generate(
              32, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'))
          .join();
      await file.writeAsString(key, flush: true);
    }
    final key = await file.readAsString();
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(key)) {
      throw const PluginMarketException('本地收藏凭据无效');
    }
    return key;
  }

  static Map<String, MarketFavorite> parseFavorites(Object? payload) {
    if (payload is! Map || payload['favorites'] is! List) {
      throw const PluginMarketException('收藏统计格式无效');
    }
    final result = <String, MarketFavorite>{};
    for (final item in payload['favorites'] as List) {
      if (item is! Map ||
          item['id'] is! String ||
          !RegExp(r'^[a-z][a-z0-9-]*$').hasMatch(item['id'] as String) ||
          item['count'] is! int ||
          (item['count'] as int) < 0 ||
          item['favorited'] is! bool ||
          (item['favorited'] == true && item['count'] == 0) ||
          result.containsKey(item['id'])) {
        throw const PluginMarketException('收藏统计格式无效');
      }
      result[item['id'] as String] =
          MarketFavorite(item['count'] as int, item['favorited'] as bool);
    }
    return result;
  }

  Future<Map<String, MarketFavorite>> _favoriteRequest(Uri uri,
      {String? id, bool? favorited}) async {
    final request = http.Request(id == null ? 'GET' : 'PUT', uri)
      ..followRedirects = false
      ..headers['Authorization'] = 'Bearer ${await _favoriteKey()}';
    if (id != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode({'id': id, 'favorited': favorited});
    }
    return (() async {
      final response = await _client.send(request);
      if (response.statusCode != 200) {
        throw const PluginMarketException('暂时无法连接收藏服务，请稍后重试');
      }
      final bytes = <int>[];
      await for (final chunk in response.stream) {
        bytes.addAll(chunk);
        if (bytes.length > 32 * 1024) {
          throw const PluginMarketException('收藏统计超过大小限制');
        }
      }
      return parseFavorites(jsonDecode(utf8.decode(bytes)));
    })()
        .timeout(const Duration(seconds: 8));
  }

  Future<Map<String, MarketFavorite>> favorites(Iterable<String> ids) async {
    final values = ids.toSet().toList();
    final result = <String, MarketFavorite>{};
    for (var i = 0; i < values.length; i += 64) {
      final batch = values.skip(i).take(64).toList();
      final states = await _favoriteRequest(Uri.parse(favoritesUrl)
          .replace(queryParameters: {'ids': batch.join(',')}));
      if (batch.any((id) => !states.containsKey(id))) {
        throw const PluginMarketException('收藏统计缺少插件数据');
      }
      result.addAll(states);
    }
    return result;
  }

  Future<MarketFavorite> setFavorite(String id, bool favorited) async {
    if (!RegExp(r'^[a-z][a-z0-9-]*$').hasMatch(id)) {
      throw const PluginMarketException('插件 ID 无效');
    }
    final states = await _favoriteRequest(Uri.parse(favoritesUrl),
        id: id, favorited: favorited);
    final state = states[id];
    if (state == null || state.favorited != favorited) {
      throw const PluginMarketException('未收到收藏确认');
    }
    return state;
  }

  Future<Map<int, int>> feedback() async {
    final bytes = await _download(
      'https://api.github.com/repos/Muzi0336/WG-plugins/issues?state=open&per_page=100',
      1024 * 1024,
      allowApi: true,
    ).timeout(const Duration(seconds: 8));
    final issues = jsonDecode(utf8.decode(bytes)) as List;
    return {
      for (final issue in issues)
        if (issue is Map &&
            !issue.containsKey('pull_request') &&
            issue['number'] is int &&
            issue['comments'] is int)
          issue['number'] as int: issue['comments'] as int
    };
  }

  bool isOfficialPackage(InstalledPlugin item) {
    return officialPluginRecords.any((record) =>
        record['id'] == item.id &&
        record['version'] == item.manifest.version &&
        record['packageSha256'] == _sha256(item.bundle.archiveBytes) &&
        record['manifestSha256'] == _sha256(item.bundle.manifestBytes) &&
        record['entrySha256'] == _sha256(item.bundle.entryBytes));
  }

  Future<List<PersonaCatalogEntry>> personaCatalog({bool force = false}) async {
    final cached = _personaCatalogMemory;
    if (!force &&
        cached != null &&
        _personaCatalogMemoryAt != null &&
        DateTime.now().difference(_personaCatalogMemoryAt!) <
            const Duration(minutes: 15)) {
      return cached;
    }
    final pending = _personaCatalogFuture;
    if (pending != null) return pending;
    final future = () async {
      final root = catalogUrl.substring(0, catalogUrl.lastIndexOf('/') + 1);
      final bytes =
          await _download('${root}index-personas.json', pluginCatalogLimit);
      final value = jsonDecode(utf8.decode(bytes));
      if (value is! List) throw const PluginMarketException('人设目录必须是数组');
      final entries = List<PersonaCatalogEntry>.unmodifiable(value
          .map(PersonaCatalogEntry.parse)
          .whereType<PersonaCatalogEntry>());
      _personaCatalogMemory = entries;
      _personaCatalogMemoryAt = DateTime.now();
      return entries;
    }();
    _personaCatalogFuture = future;
    try {
      return await future;
    } finally {
      if (identical(_personaCatalogFuture, future)) {
        _personaCatalogFuture = null;
      }
    }
  }

  bool personaInstalled(String id) =>
      File(p.join(pluginsRoot, '$id.persona.json')).existsSync();

  Future<void> installPersona(PersonaCatalogEntry entry) async {
    await _ensurePluginsRoot();
    final root = catalogUrl.substring(0, catalogUrl.lastIndexOf('/') + 1);
    final url = '${root}packages/${entry.id}-${entry.version}.zip';
    if (entry.raw['Download'] != url) {
      throw const PluginMarketException('人设下载路径与目录不一致');
    }
    final bytes = await _download(url, 1024 * 1024);
    if (_sha256(bytes) != (entry.raw['Sha256'] as String).toLowerCase()) {
      throw const PluginMarketException('人设包 SHA-256 校验失败');
    }
    await installPersonaBytes(entry, bytes);
  }

  PersonaCatalogEntry? localPersona(Uint8List bytes) =>
      _localPersona(bytes, _openZip(bytes));

  static PersonaCatalogEntry? _localPersona(Uint8List bytes, Archive archive) {
    final manifestFile =
        archive.files.where((f) => f.name == 'plugin.json').firstOrNull;
    if (manifestFile == null ||
        manifestFile.size > 8192 ||
        manifestFile.isSymbolicLink) {
      return null;
    }
    final manifest = jsonDecode(utf8.decode(manifestFile.content));
    if (manifest is! Map<String, dynamic> || manifest['Kind'] != 'persona') {
      return null;
    }
    if (bytes.length > 1024 * 1024) {
      throw const PluginMarketException('人设包超过 1 MiB');
    }
    final entry =
        PersonaCatalogEntry.parse({...manifest, 'Sha256': _sha256(bytes)});
    if (entry == null) throw const PluginMarketException('人设清单无效');
    return entry;
  }

  Future<void> installPersonaBytes(
      PersonaCatalogEntry entry, Uint8List bytes) async {
    await _ensurePluginsRoot();
    if (bytes.length > 1024 * 1024 || _sha256(bytes) != entry.raw['Sha256']) {
      throw const PluginMarketException('人设包大小或摘要无效');
    }
    final archive = ZipDecoder().decodeBytes(bytes, verify: true);
    final files = <String, ArchiveFile>{};
    for (final file in archive) {
      if (!file.isFile ||
          file.isSymbolicLink ||
          !{'plugin.json', 'persona.json'}.contains(file.name) ||
          files.containsKey(file.name) ||
          file.size > (file.name == 'plugin.json' ? 8192 : 192 * 1024)) {
        throw const PluginMarketException('人设 ZIP 内容不符合白名单');
      }
      files[file.name] = file;
    }
    if (files.length != 2) {
      throw const PluginMarketException('人设包缺少清单或 persona.json');
    }
    final manifest = jsonDecode(utf8.decode(files['plugin.json']!.content));
    for (final key in ['Id', 'Name', 'Author', 'Version', 'Api', 'Kind']) {
      if (manifest is! Map || manifest[key] != entry.raw[key]) {
        throw const PluginMarketException('人设清单与市场目录不一致');
      }
    }
    final rawDocument = jsonDecode(utf8.decode(files['persona.json']!.content));
    if (rawDocument is! Map<String, dynamic> ||
        (rawDocument.containsKey('schemaVersion') &&
            rawDocument['schemaVersion'] != 1)) {
      throw const PluginMarketException('人设数据版本无效');
    }
    final document = <String, dynamic>{'schemaVersion': 1};
    const strings = {
      'personaName': 40,
      'job': 80,
      'appearance': 400,
      'personality': 500,
      'background': 500,
      'customPrompt': 24000,
      'ownerName': 24
    };
    for (final entry in strings.entries) {
      if (!rawDocument.containsKey(entry.key)) continue;
      final value = rawDocument[entry.key];
      if (value is! String || value.length > entry.value) {
        throw PluginMarketException('人设字段无效：${entry.key}');
      }
      document[entry.key] = value.trim();
    }
    const ranges = {
      'age': [1, 120],
      'privateMaxChars': [40, 4000],
      'groupMaxChars': [20, 4000],
      'historyTurns': [4, 400],
      'groupHistoryTurns': [2, 300],
      'maxBubbles': [1, 8],
      'emojiChance': [0, 1]
    };
    for (final entry in ranges.entries) {
      if (!rawDocument.containsKey(entry.key)) continue;
      final value = rawDocument[entry.key];
      if (value is! num ||
          !value.isFinite ||
          value < entry.value.first ||
          value > entry.value.last ||
          (entry.key != 'emojiChance' && value != value.truncate())) {
        throw PluginMarketException('人设数值无效：${entry.key}');
      }
      document[entry.key] = value;
    }
    for (final key in ['masterRoast', 'proactive', 'opinions']) {
      if (!rawDocument.containsKey(key)) continue;
      if (rawDocument[key] is! bool) throw PluginMarketException('人设开关无效：$key');
      document[key] = rawDocument[key];
    }
    if (rawDocument.containsKey('emoji')) {
      if (!['关', '少', '正常', '多'].contains(rawDocument['emoji'])) {
        throw const PluginMarketException('颜文字档位无效');
      }
      document['emoji'] = rawDocument['emoji'];
    }
    if (rawDocument.containsKey('aliases')) {
      final aliases = rawDocument['aliases'];
      if (aliases is! List ||
          aliases.length > 30 ||
          aliases.any((v) => v is! String || v.length > 40)) {
        throw const PluginMarketException('人设别名无效');
      }
      document['aliases'] = aliases;
    }
    final prompt = document['customPrompt'] as String? ?? '';
    if (prompt.isEmpty &&
        !(rawDocument['schemaVersion'] == 1 &&
            (document.containsKey('personality') ||
                document.containsKey('personaName')))) {
      throw const PluginMarketException('人设需要正文或基础身份与性格');
    }
    document['customPrompt'] = prompt;
    document.addAll({
      'name': entry.name,
      'description': entry.description,
      'version': entry.version
    });
    await _atomicWrite(File(p.join(pluginsRoot, '${entry.id}.persona.json')),
        Uint8List.fromList(utf8.encode(jsonEncode(document))));
    await _atomicWrite(
        File(p.join(pluginsRoot, '${entry.id}.persona-manifest.json')),
        Uint8List.fromList(utf8.encode(jsonEncode(entry.raw))));
  }

  Future<void> uninstallPersona(String id) async {
    _requireId(id);
    final file = File(p.join(pluginsRoot, '$id.persona.json'));
    if (await file.exists()) await file.delete();
    final manifest = File(p.join(pluginsRoot, '$id.persona-manifest.json'));
    if (await manifest.exists()) await manifest.delete();
  }

  Future<List<PersonaCatalogEntry>> installedPersonas() async {
    await _ensurePluginsRoot();
    final directory = Directory(pluginsRoot);
    final result = <PersonaCatalogEntry>[];
    await for (final file in directory.list(followLinks: false)) {
      if (file is! File || !file.path.endsWith('.persona-manifest.json')) {
        continue;
      }
      try {
        final entry =
            PersonaCatalogEntry.parse(jsonDecode(await file.readAsString()));
        if (entry != null && personaInstalled(entry.id)) result.add(entry);
      } catch (_) {/* A damaged manifest cannot authorize an operation. */}
    }
    return result;
  }

  Future<List<PluginCatalogEntry>> catalog({bool force = false}) async {
    final cached = _catalogMemory;
    if (!force &&
        cached != null &&
        _catalogMemoryAt != null &&
        DateTime.now().difference(_catalogMemoryAt!) <
            const Duration(minutes: 15)) {
      return cached;
    }
    final pending = _catalogFuture;
    if (pending != null) return pending;
    final future = _loadCatalog(force: force);
    _catalogFuture = future;
    try {
      return await future;
    } finally {
      if (identical(_catalogFuture, future)) _catalogFuture = null;
    }
  }

  Future<List<PluginCatalogEntry>> _loadCatalog({required bool force}) async {
    await _ensurePluginsRoot();
    if (!force) {
      final cached = await _readCatalogCache();
      if (cached != null) {
        _catalogMemory = cached;
        _catalogMemoryAt = DateTime.now();
        return cached;
      }
    }
    final bytes = await _download(catalogUrl, pluginCatalogLimit);
    final entries = parseCatalog(bytes);
    await _atomicWrite(File(_catalogCachePath), bytes);
    _catalogMemory = entries;
    _catalogMemoryAt = DateTime.now();
    return entries;
  }

  List<PluginCatalogEntry> parseCatalog(Uint8List bytes) {
    final Object? value;
    try {
      value = jsonDecode(utf8.decode(bytes));
    } catch (error) {
      throw PluginMarketException('市场目录不是有效 JSON：$error');
    }
    if (value is! List) {
      throw const PluginMarketException('市场目录根节点必须是数组。');
    }
    final result = <PluginCatalogEntry>[];
    final seen = <String>{};
    for (final item in value) {
      final entry = PluginCatalogEntry.tryParse(item);
      if (entry == null || !seen.add(entry.id)) continue;
      result.add(entry);
    }
    return List<PluginCatalogEntry>.unmodifiable(result);
  }

  Future<PluginPackageBundle> downloadPackage(
    PluginCatalogEntry entry, {
    String? hostVersion,
  }) async {
    final bytes = await _download(entry.downloadUrl, pluginPackageLimit);
    if (bytes.length != entry.packageBytes) {
      throw const PluginMarketException('插件包大小与市场目录不一致。');
    }
    final bundle = await validatePackageAsync(bytes,
        hostVersion: hostVersion, expectedSha256: entry.packageSha256);
    if (!_sameListing(entry.manifest, bundle.manifest)) {
      throw const PluginMarketException('插件包清单与市场目录不一致。');
    }
    return bundle;
  }

  PluginPackageBundle validatePackage(Uint8List bytes) => _decodePackage(bytes);

  // 不能把含网络客户端、回调和页面状态的 service 捕获进工作 isolate。
  Future<PluginPackageBundle> validatePackageAsync(Uint8List bytes,
      {String? hostVersion, String? expectedSha256}) async {
    final bundle = await Isolate.run(
        () => _decodePackage(bytes, expectedSha256: expectedSha256));
    _ensureHostCompatible(bundle.manifest, hostVersion: hostVersion);
    return bundle;
  }

  Future<
          ({
            String? sticker,
            PersonaCatalogEntry? persona,
            PluginPackageBundle? bundle
          })>
      inspectLocalPackage(Uint8List bytes,
          {required String hostVersion, String? fileName}) async {
    final result = await Isolate.run(() {
      if (fileName != null &&
          const {'.html', '.htm', '.json'}
              .contains(p.extension(fileName).toLowerCase())) {
        final zip = _wrapLocalTheme(bytes, p.basename(fileName));
        return (sticker: null, persona: null, bundle: _decodePackage(zip));
      }
      final archive = _openZip(bytes);
      final file = archive.findFile('manifest.json');
      if (file != null &&
          file.isFile &&
          !file.isSymbolicLink &&
          file.size <= 128 * 1024) {
        final data = jsonDecode(utf8.decode(file.content));
        if (data is Map && data['format'] == 'whale-sticker-pack/1') {
          return (sticker: base64Encode(bytes), persona: null, bundle: null);
        }
      }
      final persona = _localPersona(bytes, archive);
      return (
        sticker: null,
        persona: persona,
        bundle: persona == null ? _decodePackage(bytes, opened: archive) : null
      );
    });
    final bundle = result.bundle;
    if (bundle != null) {
      _ensureHostCompatible(bundle.manifest, hostVersion: hostVersion);
    }
    return result;
  }

  static Archive _openZip(Uint8List bytes) {
    if (bytes.isEmpty || bytes.length > pluginPackageLimit) {
      throw const PluginMarketException('插件包大小超出限制。');
    }
    try {
      final decoder = ZipDecoder();
      final archive = decoder.decodeBytes(bytes, verify: true);
      if (decoder.directory.fileHeaders.length != archive.length) {
        throw const PluginMarketException('插件包包含重复条目。');
      }
      if (decoder.directory.fileHeaders.any((header) =>
          header.filename.endsWith('/') && header.uncompressedSize != 0)) {
        throw const PluginMarketException('ZIP 目录记录不能包含数据。');
      }
      return archive;
    } on PluginMarketException {
      rethrow;
    } catch (error) {
      throw PluginMarketException('插件包不是有效 ZIP：$error');
    }
  }

  static PluginPackageBundle _decodePackage(Uint8List bytes,
      {String? expectedSha256, Archive? opened}) {
    final packageHash = _sha256(bytes);
    if (expectedSha256 != null && packageHash != expectedSha256) {
      throw const PluginMarketException('插件包 SHA-256 校验失败。');
    }
    final data = _validateArchive(opened ?? _openZip(bytes));
    return PluginPackageBundle(
      archiveBytes: Uint8List.fromList(bytes),
      theme: data.theme,
      manifestBytes: data.manifestBytes,
      entryBytes: data.entryBytes,
      manifest: data.manifest,
      packageSha256: packageHash,
      manifestSha256: _sha256(data.manifestBytes),
      entrySha256: _sha256(data.entryBytes),
      files: data.files,
    );
  }

  // 随应用发布的资源沿用插件格式校验，免去运行时压缩、解压和安装副本。
  static Future<LauncherExecutableTheme> prepareBundledTheme(
          String id, Map<String, Uint8List> assets, String hostVersion) =>
      Isolate.run(() {
        final archive = Archive();
        for (final asset in assets.entries) {
          archive.addFile(ArchiveFile.bytes(asset.key, asset.value));
        }
        final data = _validateArchive(archive, bundled: true);
        final theme = data.theme;
        if (theme == null ||
            theme.id != id ||
            !data.manifest.isExecutableTheme ||
            theme.version != data.manifest.version) {
          throw const LauncherThemeException('内置主题与清单不一致。');
        }
        if (hostVersion.isNotEmpty) {
          data.manifest.ensureHostCompatible(hostVersion);
        }
        return LauncherExecutableTheme.parse(
          package: theme,
          installDirectory: '',
          archiveFiles: assets.keys.toSet(),
          verifiedFiles: data.files,
        );
      });

  static ({
    PluginManifest manifest,
    Uint8List manifestBytes,
    Uint8List entryBytes,
    LauncherThemePackage? theme,
    Map<String, Uint8List> files,
  }) _validateArchive(Archive archive, {bool bundled = false}) {
    if (archive.length > 62) {
      throw const PluginMarketException('ZIP 最多允许 62 个条目。');
    }
    ArchiveFile? manifestFile;
    var total = 0;
    final paths = <String>{};
    final directories = <String>[];
    final files = <String, ArchiveFile>{};
    for (final file in archive) {
      final name = file.name;
      final directory = file.isDirectory && name.endsWith('/');
      final path = directory ? name.substring(0, name.length - 1) : name;
      if (!_safeArchivePath(path)) {
        throw PluginMarketException('插件包包含不安全路径：$name');
      }
      if (file.isSymbolicLink) {
        throw PluginMarketException('插件包包含符号链接：$name');
      }
      if (!paths.add(path.toLowerCase())) {
        throw PluginMarketException('插件包包含重复条目：$name');
      }
      if (directory && file.size == 0) {
        directories.add(name);
        continue;
      }
      if (!file.isFile) {
        throw PluginMarketException('插件包根目录只允许普通文件：$name');
      }
      total += file.size;
      if (file.size <= 0 || total > pluginPackageLimit) {
        throw PluginMarketException('ZIP 条目过大：$name');
      }
      files[name] = file;
      if (name == 'plugin.json') {
        if (file.size > pluginManifestLimit) {
          throw const PluginMarketException('plugin.json 超过 32 KiB。');
        }
        manifestFile = file;
      }
    }
    if (manifestFile == null) {
      throw const PluginMarketException('插件包缺少 plugin.json。');
    }
    final manifestBytes = Uint8List.fromList(manifestFile.content);
    final PluginManifest manifest;
    try {
      manifest = PluginManifest.parse(
        jsonDecode(utf8.decode(manifestBytes)),
      );
    } on FormatException catch (error) {
      throw PluginMarketException('插件清单不是 UTF-8 JSON：$error');
    }
    // 常见压缩工具会给 ui/ 等目录写入空记录。只允许已声明主题文件的父目录，
    // 安装时仍根据文件清单建目录，忽略这些记录本身。
    if (directories.any((path) =>
        !manifest.isTheme ||
        !files.keys.any((name) => name.startsWith(path)))) {
      throw const PluginMarketException('ZIP 中含有未使用的目录。');
    }
    final entryFile = files[manifest.entry];
    if (entryFile == null) {
      throw PluginMarketException('插件包缺少入口 ${manifest.entry}。');
    }
    final entryLimit = manifest.isTheme
        ? pluginThemeLimit
        : switch (manifest.level) {
            1 || 2 || 3 => pluginWasmLimit,
            4 => pluginNodeLimit,
            _ => 0,
          };
    if (entryFile.size <= 0 || entryFile.size > entryLimit) {
      throw PluginMarketException(
        '${manifest.entry} 大小必须在 1 到 $entryLimit 字节之间。',
      );
    }
    final entryBytes = Uint8List.fromList(entryFile.content);
    final bundleFiles = <String, Uint8List>{};
    LauncherThemePackage? parsedTheme;
    if (manifest.isTheme) {
      try {
        final theme = LauncherThemePackage.parse(
          entryBytes,
          allowExecutable: manifest.isExecutableTheme,
          isBundled: bundled,
        );
        parsedTheme = theme;
        if (theme.id != manifest.id) {
          throw const PluginMarketException(
            'theme.json 的 id 必须与插件清单 id 一致。',
          );
        }
        final dialogMinimum = themeDialogContract['minAppVersion'] as String;
        if (theme.dialogStyle.values.keys.any(
                (key) => !const {'surface', 'border', 'corner'}.contains(key)) &&
            _compareNumericVersions(manifest.minAppVersion, dialogMinimum) < 0) {
          throw PluginMarketException(
              '扩展弹窗样式要求 minAppVersion 至少为 $dialogMinimum。');
        }
        final expectedFiles = <String>{'plugin.json', manifest.entry};
        if (manifest.isExecutableTheme && theme.hasResources) {
          final executable = LauncherExecutableTheme.parse(
            package: theme,
            installDirectory: '',
            archiveFiles: files.keys.toSet(),
          );
          if (executable.fullSurface != null &&
              _compareNumericVersions(
                      manifest.minAppVersion, pluginFullThemeMinAppVersion) <
                  0) {
            throw const PluginMarketException(
                '完整 HTML 主题要求 minAppVersion 至少为 $pluginFullThemeMinAppVersion。');
          }
          if (executable.usesExtendedAssets &&
              _compareNumericVersions(
                      manifest.minAppVersion, ThemeWebAssets.minAppVersion) <
                  0) {
            throw const PluginMarketException(
                'WebView2 声明和扩展主题资源要求 minAppVersion 至少为 4.10.0。');
          }
          final textEntries = <String>{};
          for (final surface in executable.surfaces) {
            expectedFiles.add(surface.entry);
            if (surface.script.isNotEmpty) expectedFiles.add(surface.script);
            final limit = surface.engine == LauncherThemeSurfaceEngine.widget
                ? LauncherExecutableTheme.maxWidgetBytes
                : LauncherExecutableTheme.maxSurfaceBytes;
            final asset = files[surface.entry]!;
            if (asset.size <= 0 || asset.size > limit) {
              throw PluginMarketException('主题界面资源大小无效：${surface.entry}');
            }
            if (surface.engine == LauncherThemeSurfaceEngine.widget) {
              LauncherExecutableTheme.validateWidgetDocument(asset.content);
            } else {
              textEntries.add(surface.entry);
            }
            if (surface.script.isNotEmpty) {
              textEntries.add(surface.script);
              final script = files[surface.script]!;
              if (script.size <= 0 ||
                  script.size > LauncherExecutableTheme.maxSurfaceBytes) {
                throw PluginMarketException('主题脚本大小无效：${surface.script}');
              }
            }
          }
          for (final resource in executable.assets) {
            expectedFiles.add(resource);
            final file = files[resource]!;
            if (file.size <= 0 ||
                file.size > LauncherExecutableTheme.maxSurfaceBytes) {
              throw PluginMarketException('主题附加资源大小无效：$resource');
            }
            ThemeWebAssets.validate(resource, file.content);
          }
          if (theme.backgroundImage.isNotEmpty) {
            expectedFiles.add(theme.backgroundImage);
            final background = files[theme.backgroundImage]!;
            if (background.size <= 0 ||
                background.size > LauncherExecutableTheme.maxBackgroundBytes) {
              throw PluginMarketException('主题背景图大小无效：${theme.backgroundImage}');
            }
          }
          if (theme.backgroundHtml.isNotEmpty) {
            textEntries.add(theme.backgroundHtml);
            expectedFiles.add(theme.backgroundHtml);
            final wallpaper = files[theme.backgroundHtml]!;
            if (wallpaper.size <= 0 ||
                wallpaper.size > LauncherExecutableTheme.maxSurfaceBytes) {
              throw PluginMarketException(
                  'HTML 壁纸大小无效：${theme.backgroundHtml}');
            }
          }
          if (theme.backgroundScript.isNotEmpty) {
            textEntries.add(theme.backgroundScript);
            expectedFiles.add(theme.backgroundScript);
            final script = files[theme.backgroundScript]!;
            if (script.size <= 0 ||
                script.size > LauncherExecutableTheme.maxSurfaceBytes) {
              throw PluginMarketException('壁纸脚本大小无效：${theme.backgroundScript}');
            }
          }
          for (final name in textEntries) {
            utf8.decode(files[name]!.content);
          }
        }
        if (files.keys.toSet().length != expectedFiles.length ||
            !files.keys.toSet().containsAll(expectedFiles)) {
          throw const PluginMarketException(
            '主题 ZIP 含未声明文件或缺少已声明资源。',
          );
        }
        for (final name in expectedFiles) {
          if (name != 'plugin.json' && name != manifest.entry) {
            bundleFiles[name] = Uint8List.fromList(files[name]!.content);
          }
        }
      } on PluginMarketException {
        rethrow;
      } on LauncherThemeException catch (error) {
        throw PluginMarketException('主题包格式无效：${error.message}');
      } on FormatException catch (error) {
        throw PluginMarketException('主题包格式无效：$error');
      }
    } else if (files.length != 2 ||
        !files.keys.toSet().containsAll(<String>[
          'plugin.json',
          manifest.entry,
        ])) {
      throw const PluginMarketException(
        '安装 ZIP 根目录只能包含 plugin.json 和该等级入口。',
      );
    }
    return (
      theme: parsedTheme,
      manifestBytes: manifestBytes,
      entryBytes: entryBytes,
      manifest: manifest,
      files: Map<String, Uint8List>.unmodifiable(bundleFiles),
    );
  }

  PluginPackageBundle validatePackageFile(
    String path, {
    String? hostVersion,
  }) {
    final file = File(path);
    if (!file.existsSync()) {
      throw const PluginMarketException('选择的插件包不存在。');
    }
    final length = file.lengthSync();
    if (length <= 0 || length > pluginPackageLimit) {
      throw const PluginMarketException('插件包大小超出限制。');
    }
    final bundle = validatePackage(file.readAsBytesSync());
    _ensureHostCompatible(bundle.manifest, hostVersion: hostVersion);
    return bundle;
  }

  Future<InstalledPlugin> install(
    PluginPackageBundle bundle, {
    bool replaceExisting = false,
    String? hostVersion,
  }) =>
      _installations.exclusive(() => _install(bundle,
          replaceExisting: replaceExisting, hostVersion: hostVersion));

  Future<InstalledPlugin> _install(PluginPackageBundle bundle,
      {required bool replaceExisting, String? hostVersion}) async {
    final manifest = bundle.manifest;
    _requireId(manifest.id);
    _ensureHostCompatible(manifest, hostVersion: hostVersion);
    final roots = await _installedRoots();
    final id = manifest.id;
    final old =
        await Isolate.run(() => _beforeInstall(roots, id, replaceExisting));
    if (old != null) {
      if (!replaceExisting) {
        throw const PluginMarketException('该插件 ID 已安装，请先卸载或选择更新。');
      }
      if (old.manifest.author.toLowerCase() != manifest.author.toLowerCase()) {
        throw const PluginMarketException('插件 ID 已被其他作者占用。');
      }
      if (old.manifest.isTheme != manifest.isTheme) {
        throw const PluginMarketException('主题与普通插件不能互相覆盖，请先卸载。');
      }
    }
    final installed = manifest.isTheme
        ? await _installVersionedTheme(bundle, old: old)
        : await _installPlugin(bundle, old);
    _installations.publish(PluginChangeKind.installed, installed);
    return installed;
  }

  static Future<InstalledPlugin?> _beforeInstall(
      List<String> roots, String id, bool replaceExisting) async {
    final old = (await _readInstalled(roots, id: id)).firstOrNull;
    LegacyPluginMigration._checkLegacyReplacement(roots, id, old);
    if (old != null) return old;
    // 先按文件名判断余量，只有可能达到上限时才解压并统计有效包。
    final ids = <String>{};
    for (final root in roots) {
      if (_diskType(root) != FileSystemEntityType.directory) continue;
      if (!replaceExisting && File(p.join(root, '$id.zip')).existsSync()) {
        throw const PluginMarketException('该插件 ID 已安装，请先卸载或选择更新。');
      }
      for (final entry in Directory(root).listSync(followLinks: false)) {
        if (entry is! File || p.extension(entry.path) != '.zip') continue;
        final name = p.basenameWithoutExtension(entry.path);
        if (RegExp(r'^[a-z][a-z0-9-]{0,47}$').hasMatch(name)) ids.add(name);
      }
    }
    if (ids.length >= pluginMaxInstalled &&
        (await _readInstalled(roots)).length >= pluginMaxInstalled) {
      throw const PluginMarketException('最多只能安装 $pluginMaxInstalled 个插件。');
    }
    return null;
  }

  Future<InstalledPlugin> _installPlugin(
      PluginPackageBundle bundle, InstalledPlugin? old) async {
    final manifest = bundle.manifest;
    final zipFile = File(_zipPath(manifest.id));
    final installDir = Directory(_installPath(manifest.id));
    if (FileSystemEntity.typeSync(installDir.path, followLinks: false) ==
        FileSystemEntityType.link) {
      throw const PluginMarketException('插件安装目录不能是符号链接。');
    }
    await installDir.create(recursive: true);
    final oldEntry =
        old == null ? null : File(p.join(installDir.path, old.manifest.entry));
    final oldAssets = old?.bundle.files.keys.toSet() ?? const <String>{};
    final newAssets = bundle.files.keys.toSet();
    final targets = <File>[
      zipFile,
      File(p.join(installDir.path, 'plugin.json')),
      File(p.join(installDir.path, manifest.entry)),
      File(p.join(installDir.path, 'grant.json')),
      File(p.join(installDir.path, 'settings.json')),
      for (final name in <String>{...oldAssets, ...newAssets})
        File(p.join(installDir.path, name)),
      if (oldEntry != null &&
          old != null &&
          old.manifest.entry != manifest.entry)
        oldEntry,
    ];
    final snapshots = <String, Uint8List?>{};
    for (final target in targets) {
      if (FileSystemEntity.typeSync(target.path, followLinks: false) ==
          FileSystemEntityType.link) {
        throw PluginMarketException('插件文件不能是符号链接：${target.path}');
      }
      snapshots[target.path] =
          await target.exists() ? await target.readAsBytes() : null;
    }

    try {
      if (oldEntry != null &&
          old != null &&
          old.manifest.entry != manifest.entry &&
          await oldEntry.exists()) {
        await oldEntry.delete();
      }
      await _atomicWrite(zipFile, bundle.archiveBytes);
      await _atomicWrite(
        File(p.join(installDir.path, 'plugin.json')),
        bundle.manifestBytes,
      );
      await _atomicWrite(
        File(p.join(installDir.path, manifest.entry)),
        bundle.entryBytes,
      );
      for (final entry in bundle.files.entries) {
        final target = File(p.join(installDir.path, entry.key));
        await target.parent.create(recursive: true);
        await _atomicWrite(target, entry.value);
      }
      for (final name in oldAssets.difference(newAssets)) {
        final stale = File(p.join(installDir.path, name));
        if (await stale.exists()) await stale.delete();
      }
      final grant = File(p.join(installDir.path, 'grant.json'));
      if (await grant.exists()) await grant.delete();
      final dataDir = Directory(p.join(installDir.path, 'data'));
      if (FileSystemEntity.typeSync(dataDir.path, followLinks: false) ==
          FileSystemEntityType.link) {
        throw const PluginMarketException('插件 data 目录不能是符号链接。');
      }
      await dataDir.create(recursive: true);
    } catch (error) {
      for (final target in targets) {
        try {
          final old = snapshots[target.path];
          if (old == null) {
            if (await target.exists()) await target.delete();
          } else {
            await _atomicWrite(target, old);
          }
        } catch (_) {}
      }
      if (error is PluginMarketException) rethrow;
      throw PluginMarketException('安装失败，已回滚：$error');
    }
    return InstalledPlugin(
      manifest: manifest,
      bundle: bundle,
      enabled: false,
      installDirectory: installDir.path,
    );
  }

  Future<InstalledPlugin> _installVersionedTheme(
    PluginPackageBundle bundle, {
    InstalledPlugin? old,
  }) async {
    final id = bundle.manifest.id;
    final themeRoot = Directory(_installPath(id));
    final versions = Directory(p.join(themeRoot.path, 'versions'));
    for (final directory in [themeRoot, versions]) {
      if (FileSystemEntity.typeSync(directory.path, followLinks: false) ==
          FileSystemEntityType.link) {
        throw const PluginMarketException('主题版本目录不能是符号链接。');
      }
      await directory.create(recursive: true);
    }
    final destination = Directory(p.join(versions.path, bundle.packageSha256));
    if (FileSystemEntity.typeSync(destination.path, followLinks: false) ==
        FileSystemEntityType.link) {
      throw const PluginMarketException('主题版本目录不能是符号链接。');
    }
    final expected = <String, Uint8List>{
      'plugin.json': bundle.manifestBytes,
      bundle.manifest.entry: bundle.entryBytes,
      ...bundle.files,
    };
    if (await destination.exists()) {
      final path = destination.path;
      if (!await Isolate.run(() => expected.entries.every(
          (entry) => _matchesInstalledFile(path, entry.key, entry.value)))) {
        throw const PluginMarketException('已有主题版本资源损坏，拒绝复用。');
      }
    } else {
      final staging = await versions.createTemp('.theme-staging-');
      try {
        for (final entry in expected.entries) {
          final file = File(p.join(staging.path, entry.key));
          await file.parent.create(recursive: true);
          await file.writeAsBytes(entry.value, flush: true);
        }
        await staging.rename(destination.path);
      } finally {
        if (await staging.exists()) await staging.delete(recursive: true);
      }
    }
    if (old != null && old.bundle.packageSha256 != bundle.packageSha256) {
      await _commitThemeFile(File(p.join(pluginsRoot, '$id.previous.zip')),
          old.bundle.archiveBytes);
    }
    await _commitThemeFile(File(_zipPath(id)), bundle.archiveBytes);
    return InstalledPlugin(
        manifest: bundle.manifest,
        bundle: bundle,
        enabled: false,
        installDirectory: destination.path);
  }

  Future<InstalledPlugin> rollbackTheme(String id, {String? expectedSha256}) =>
      _installations.exclusive(() => _rollbackTheme(id, expectedSha256));

  Future<InstalledPlugin> _rollbackTheme(
      String id, String? expectedSha256) async {
    _requireId(id);
    final installed = await _findInstalled(id, expectedSha256);
    if (installed == null || !installed.manifest.isTheme) {
      throw const PluginMarketException('主题尚未安装。');
    }
    final versioned =
        p.basename(p.dirname(installed.installDirectory)) == 'versions';
    final themeRoot = versioned
        ? p.dirname(p.dirname(installed.installDirectory))
        : installed.installDirectory;
    final previous = File(p.join(p.dirname(themeRoot), '$id.previous.zip'));
    if (_diskType(previous.path) != FileSystemEntityType.file ||
        await previous.length() > pluginPackageLimit) {
      throw const PluginMarketException('没有可恢复的上一版主题。');
    }
    final bundle = await validatePackageAsync(await previous.readAsBytes());
    if (!bundle.manifest.isTheme ||
        bundle.manifest.id != id ||
        bundle.manifest.author.trim().toLowerCase() !=
            installed.manifest.author.trim().toLowerCase()) {
      throw const PluginMarketException('主题回滚包身份不一致。');
    }
    return _install(bundle, replaceExisting: true);
  }

  Future<void> _commitThemeFile(File target, Uint8List bytes) async {
    final backup = File('${target.path}.theme-backup');
    final temporary = File('${target.path}.theme-pending');
    for (final file in [target, backup, temporary]) {
      if (FileSystemEntity.typeSync(file.path, followLinks: false) ==
          FileSystemEntityType.link) {
        throw const PluginMarketException('主题事务文件不能是符号链接。');
      }
    }
    await temporary.writeAsBytes(bytes, flush: true);
    if (await target.exists()) {
      if (await backup.exists()) await backup.delete();
      await target.rename(backup.path);
    }
    try {
      await temporary.rename(target.path);
    } catch (_) {
      if (!await target.exists() && await backup.exists()) {
        await backup.rename(target.path);
      }
      rethrow;
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
    if (await backup.exists()) await backup.delete();
  }

  Future<void> _recoverThemeTransactions() async {
    for (final root in <String>{pluginsRoot, preferredPluginsRoot}) {
      final directory = Directory(root);
      if (_diskType(root)!=FileSystemEntityType.directory) continue;
      await for (final file in directory.list(followLinks: false)) {
        if (file is! File ||
            !RegExp(r'^[a-z][a-z0-9-]{0,47}(?:\.previous)?\.zip\.theme-backup$')
                .hasMatch(p.basename(file.path))) {
          continue;
        }
        final target = File(
            file.path.substring(0, file.path.length - '.theme-backup'.length));
        if (FileSystemEntity.typeSync(target.path, followLinks: false) ==
            FileSystemEntityType.link) {
          continue;
        }
        if (await target.exists()) {
          await file.delete();
        } else {
          await file.rename(target.path);
        }
      }
    }
  }

  Future<List<String>> _installedRoots() async {
    await _ensurePluginsRoot();
    _recoverLegacyUpgrades();
    await _recoverThemeTransactions();
    return <String>{pluginsRoot, preferredPluginsRoot}.toList();
  }

  Future<List<InstalledPlugin>> listInstalled() async {
    final roots = await _installations.exclusive(_installedRoots);
    return Isolate.run(() => _readInstalled(roots));
  }

  Future<List<InstalledPlugin>> _listInstalledUnlocked() async {
    final roots = await _installedRoots();
    return Isolate.run(() => _readInstalled(roots));
  }

  /// 启动、切换和授权只验证对应的包，避免无关的大 ZIP 拖慢每次操作。
  Future<InstalledPlugin?> findInstalled(String id,
      {bool prepareTheme = false, String? selectedThemeSha256}) async {
    _requireId(id);
    final roots = await _installations.exclusive(_installedRoots);
    final found = await Isolate.run(() => _readInstalled(roots,
        id: id,
        prepareTheme: prepareTheme,
        selectedThemeSha256: selectedThemeSha256));
    return found.firstOrNull;
  }

  Future<InstalledPlugin?> _findInstalled(
      String id, String? expectedSha256) async {
    _requireId(id);
    final roots = await _installedRoots();
    final item =
        (await Isolate.run(() => _readInstalled(roots, id: id))).firstOrNull;
    if (expectedSha256 != null &&
        item?.bundle.packageSha256 != expectedSha256) {
      throw const PluginMarketException('插件已更改，请刷新后重新确认。');
    }
    return item;
  }

  static Future<List<InstalledPlugin>> _readInstalled(List<String> roots,
      {String? id,
      bool prepareTheme = false,
      String? selectedThemeSha256}) async {
    final result = <InstalledPlugin>[];
    for (final root in roots) {
      final directory = Directory(root);
      if (FileSystemEntity.typeSync(root, followLinks: false) !=
          FileSystemEntityType.directory) {
        continue;
      }
      if (id != null) {
        final item = await _readPackage(File(p.join(root, '$id.zip')), id,
            prepareTheme: prepareTheme);
        if (item == null) continue;
        if (selectedThemeSha256 == null ||
            item.bundle.packageSha256 == selectedThemeSha256) {
          return [item];
        }
        // 热更新后的下一次启动只能恢复上次确认的包，不能凭相同版本号或 theme.json 执行新脚本。
        if (!item.manifest.isTheme) return const [];
        final previous = await _readPackage(
            File(p.join(root, '$id.previous.zip')), id,
            prepareTheme: prepareTheme);
        if (previous != null &&
            previous.manifest.isTheme &&
            previous.bundle.packageSha256 == selectedThemeSha256 &&
            previous.manifest.author.toLowerCase() ==
                item.manifest.author.toLowerCase()) {
          return [previous];
        }
        return const [];
      }
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is! File || p.extension(entity.path) != '.zip') continue;
        final name = p.basenameWithoutExtension(entity.path);
        // .previous.zip 只供显式回滚，不重复解压或计入已安装数。
        if (!RegExp(r'^[a-z][a-z0-9-]{0,47}$').hasMatch(name) ||
            result.any((item) => item.id == name)) {
          continue;
        }
        final item = await _readPackage(entity, name);
        if (item != null) result.add(item);
      }
    }
    result.sort((a, b) => a.manifest.name.compareTo(b.manifest.name));
    return List<InstalledPlugin>.unmodifiable(result);
  }

  /// 找出只剩 `data/` 的插件目录。
  ///
  /// 卸载会删除包和入口，但保留用户数据；扫描结果为空时把它列出来，
  /// 避免误以为插件还在而反复刷新。
  List<String> residualPluginDataIds() {
    final ids = <String>{};
    for (final root in <String>{pluginsRoot, preferredPluginsRoot}) {
      final directory = Directory(root);
      if (!directory.existsSync()) continue;
      for (final entity in directory.listSync(followLinks: false)) {
        if (entity is! Directory) continue;
        final id = p.basename(entity.path);
        if (!RegExp(r'^[a-z][a-z0-9-]{0,47}$').hasMatch(id)) continue;
        if (File(p.join(root, '$id.zip')).existsSync()) continue;
        if (File(p.join(entity.path, 'plugin.json')).existsSync()) continue;
        if (!Directory(p.join(entity.path, 'data')).existsSync()) continue;
        ids.add(id);
      }
    }
    final result = ids.toList()..sort();
    return List<String>.unmodifiable(result);
  }

  static Future<InstalledPlugin?> _readPackage(File file, String id,
      {bool prepareTheme = false}) async {
    try {
      if (FileSystemEntity.typeSync(file.path, followLinks: false) !=
          FileSystemEntityType.file) {
        return null;
      }
      final length = file.lengthSync();
      if (length <= 0 || length > pluginPackageLimit) return null;
      final bundle = _decodePackage(file.readAsBytesSync());
      if (bundle.manifest.id != id) return null;
      final root = p.join(file.parent.path, id);
      final version = p.join(root, 'versions', bundle.packageSha256);
      final installDir =
          bundle.manifest.isTheme && Directory(version).existsSync()
              ? version
              : root;
      for (final directory in [
        root,
        if (installDir != root) ...[p.dirname(version), version]
      ]) {
        if (FileSystemEntity.typeSync(directory, followLinks: false) !=
            FileSystemEntityType.directory) {
          return null;
        }
      }
      final expected = {
        'plugin.json': bundle.manifestBytes,
        bundle.manifest.entry: bundle.entryBytes,
        ...bundle.files,
      };
      for (final entry in expected.entries) {
        if (!_matchesInstalledFile(installDir, entry.key, entry.value)) {
          return null;
        }
      }
      final package = bundle.theme;
      final executable = prepareTheme && package != null && package.hasResources
          ? LauncherExecutableTheme.parse(
              package: package,
              installDirectory: installDir,
              archiveFiles: expected.keys.toSet(),
              verifiedFiles: bundle.files,
              packageSha256: bundle.packageSha256,
            )
          : null;
      return InstalledPlugin(
        manifest: bundle.manifest,
        bundle: bundle,
        enabled: await _isEnabled(bundle, installDir),
        installDirectory: installDir,
        preparedTheme: executable,
      );
    } catch (_) {
      // 损坏、缺失或正在替换的包不能用于授权。
      return null;
    }
  }

  static bool _matchesInstalledFile(
      String root, String name, Uint8List expected) {
    var current = root;
    final parts = name.split('/');
    for (final part in parts.take(parts.length - 1)) {
      current = p.join(current, part);
      if (FileSystemEntity.typeSync(current, followLinks: false) !=
          FileSystemEntityType.directory) {
        return false;
      }
    }
    final file = File(p.join(current, parts.last));
    if (FileSystemEntity.typeSync(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        file.lengthSync() != expected.length) {
      return false;
    }
    // 已有通过验证的原始字节，逐字节比对避免再次计算两份大文件的摘要。
    final actual = file.readAsBytesSync();
    if (actual.length != expected.length) return false;
    for (var i = 0; i < actual.length; i++) {
      if (actual[i] != expected[i]) return false;
    }
    return true;
  }

  Future<void> enable(
    String id, [
    PluginInstallPermissions permissions = const PluginInstallPermissions(),
  ]) async {
    final version = hostVersion;
    await _installations.exclusive(
        () => _enable(id, permissions, version.isEmpty ? null : version));
  }

  /// Enables a plugin after checking compatibility against an explicit host
  /// version (used by launcher pages and the phone console, whose displayed
  /// version is the source of truth).
  Future<void> enableForHost(
    String id,
    String hostVersion, [
    PluginInstallPermissions permissions = const PluginInstallPermissions(),
    String? expectedSha256,
  ]) async {
    await _installations.exclusive(() =>
        _enable(id, permissions, hostVersion, expectedSha256: expectedSha256));
  }

  Future<void> _enable(
      String id, PluginInstallPermissions permissions, String? hostVersion,
      {String? expectedSha256}) async {
    final item = await _findInstalled(id, expectedSha256);
    if (item == null) {
      throw const PluginMarketException('插件尚未安装。');
    }
    final manifest = item.manifest;
    if (hostVersion != null) {
      manifest.ensureHostCompatible(hostVersion, appEpoch: hostEpoch);
    }
    if (manifest.isTheme) {
      return;
    }
    if (manifest.requiresFullAccess && !permissions.fullAccessApproved) {
      throw const PluginMarketException('4 级插件需要明确确认完整系统权限。');
    }
    List<String> selection(
      List<String>? requested,
      List<String> allowed,
      String label,
    ) {
      if (requested == null) return allowed;
      final allowedSet = allowed.toSet();
      final seen = <String>{};
      final result = <String>[];
      for (final value in requested) {
        if (value.isEmpty || !seen.add(value) || !allowedSet.contains(value)) {
          throw PluginMarketException('$label 授权包含未声明、重复或不可用的项。');
        }
        result.add(value);
      }
      return result;
    }

    final approvedProviders = selection(
      permissions.approvedProviders,
      manifest.provides.keys.toList(growable: false),
      'provider',
    );
    final needsChat = manifest.requiresChatAccessFor(approvedProviders);
    if (needsChat && !permissions.chatAccessApproved) {
      throw const PluginMarketException('3 级插件需要明确确认聊天数据访问。');
    }
    // Explicit selection may include the independently authorized calls; the
    // default list intentionally omits them (never auto-granted).
    final requestedCalls = permissions.approvedCalls == null
        ? manifest.defaultCalls.toList(growable: false)
        : selection(
            permissions.approvedCalls,
            manifest.availableCalls.toList(growable: false),
            'call',
          );
    final approvedDataAccess = selection(
      permissions.approvedDataAccess,
      manifest.dataAccess,
      'dataAccess',
    );
    final settings =
        manifest._storedSettings(await _readSettings(item.installDirectory));
    _validateSettings(manifest, settings);
    final grant = <String, dynamic>{
      'enabled': true,
      'level': manifest.level!,
      'fullAccess': manifest.requiresFullAccess,
      'nodeFullConfirmed': manifest.requiresFullAccess,
      'chatConfirmed': needsChat,
      'approvedDataAccess': manifest.level == 3 && !needsChat
          ? const <String>[]
          : approvedDataAccess,
      'epoch': _uuidLike(),
      'packageHash': item.bundle.packageSha256,
      'manifestHash': item.bundle.manifestSha256,
      'entryHash': item.bundle.entrySha256,
      'approvedCalls': requestedCalls,
      'approvedProviders': approvedProviders,
      'settings': settings,
    };
    await _atomicWrite(
      File(p.join(item.installDirectory, 'grant.json')),
      Uint8List.fromList(utf8.encode(jsonEncode(grant))),
    );
    _installations.publish(PluginChangeKind.enabled, item._withEnabled(true));
  }

  Future<void> disable(String id, {String? expectedSha256}) =>
      _installations.exclusive(() async {
        final installed = await _findInstalled(id, expectedSha256);
        if (installed == null) return;
        await _removeGrant(installed);
        _installations.publish(
            PluginChangeKind.disabled, installed._withEnabled(false));
      });

  Future<void> _removeGrant(InstalledPlugin installed) async {
    final grant = File(p.join(installed.installDirectory, 'grant.json'));
    if (await grant.exists()) await grant.delete();
  }

  Future<void> uninstall(String id, {String? expectedSha256}) =>
      _installations.exclusive(() async {
        final installedPlugin = await _findInstalled(id, expectedSha256);
        if (installedPlugin == null) return;
        await _uninstall(installedPlugin);
        _installations.publish(PluginChangeKind.removed, installedPlugin,
            hasResidualData: !installedPlugin.manifest.isTheme &&
                _diskType(p.join(installedPlugin.installDirectory, 'data')) ==
                    FileSystemEntityType.directory);
      });

  Future<void> _uninstall(InstalledPlugin installedPlugin) async {
    final id = installedPlugin.id;
    await _removeGrant(installedPlugin);
    if (installedPlugin.manifest.isTheme) {
      final versioned =
          p.basename(p.dirname(installedPlugin.installDirectory)) == 'versions';
      final themeRoot = versioned
          ? p.dirname(p.dirname(installedPlugin.installDirectory))
          : installedPlugin.installDirectory;
      final root = p.dirname(themeRoot);
      for (final suffix in [
        '.zip',
        '.previous.zip',
        '.zip.theme-backup',
        '.previous.zip.theme-backup'
      ]) {
        final file = File(p.join(root, '$id$suffix'));
        if (await file.exists()) await file.delete();
      }
      final directory = Directory(themeRoot);
      if (await directory.exists()) await directory.delete(recursive: true);
      return;
    }
    final root = p.dirname(installedPlugin.installDirectory);
    final zip = File(p.join(root, '$id.zip'));
    if (await zip.exists()) await zip.delete();
    final installDir = Directory(installedPlugin.installDirectory);
    if (!await installDir.exists()) return;
    for (final name in <String>{
      'plugin.json',
      'theme.json',
      'plugin.wasm',
      'plugin.js',
      'settings.json',
      installedPlugin.manifest.entry,
      ...installedPlugin.bundle.files.keys,
    }) {
      final file = File(p.join(installDir.path, name));
      if (name == 'data') continue;
      if (await file.exists()) await file.delete();
    }
  }

  Future<Map<String, dynamic>> readSettings(String id) async {
    final installed = await findInstalled(id);
    if (installed == null) return <String, dynamic>{};
    return installed.manifest
        .editableSettings(await _readSettings(installed.installDirectory));
  }

  Future<Map<String, dynamic>> _readSettings(String directory) async {
    final file = File(p.join(directory, 'settings.json'));
    if (!await file.exists()) return <String, dynamic>{};
    try {
      final value = jsonDecode(await file.readAsString());
      return value is Map<String, dynamic>
          ? Map<String, dynamic>.from(value)
          : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  static List<int> _validateSettings(
      PluginManifest manifest, Map<String, dynamic> settings) {
    final encoded = utf8.encode(jsonEncode(settings));
    if (encoded.length > pluginSettingsLimit) {
      throw const PluginMarketException('插件设置超过 64 KiB。');
    }
    final schema = manifest.settingsSchema;
    if (schema != null) validatePluginSettings(schema, settings);
    return encoded;
  }

  Future<void> saveSettings(String id, Map<String, dynamic> settings,
          {String? expectedSha256}) =>
      _installations
          .exclusive(() => _saveSettings(id, settings, expectedSha256));

  Future<void> _saveSettings(
      String id, Map<String, dynamic> settings, String? expectedSha256) async {
    final installed = await _findInstalled(id, expectedSha256);
    if (installed == null) {
      throw const PluginMarketException('插件尚未安装。');
    }
    final stored = installed.manifest._storedSettings(settings);
    final encoded = _validateSettings(installed.manifest, stored);
    final installDir = installed.installDirectory;
    if (FileSystemEntity.typeSync(installDir, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const PluginMarketException('插件尚未安装。');
    }
    final file = File(p.join(installDir, 'settings.json'));
    await _atomicWrite(file, Uint8List.fromList(encoded));
    final grantFile = File(p.join(installDir, 'grant.json'));
    if (await grantFile.exists()) {
      try {
        final value = jsonDecode(await grantFile.readAsString());
        if (value is Map<String, dynamic>) {
          value['settings'] = stored;
          await _atomicWrite(
            grantFile,
            Uint8List.fromList(utf8.encode(jsonEncode(value))),
          );
        }
      } catch (_) {
        await grantFile.delete();
      }
    }
    _installations.publish(PluginChangeKind.settings,
        installed._withEnabled(await _isEnabled(installed.bundle, installDir)));
  }

  Future<Uint8List> fetchReadmeImage(
      PluginCatalogEntry entry, String source) async {
    final root = catalogUrl.substring(0, catalogUrl.lastIndexOf('/') + 1);
    final value = source.trim();
    final uri = Uri.tryParse(value);
    String path;
    if (uri != null && uri.hasScheme) {
      if (!value.startsWith(root) || uri.scheme != 'https') {
        throw const PluginMarketException('图片地址不在市场仓库');
      }
      path = value.substring(root.length);
    } else {
      final base = entry.readme?.path ?? 'plugins/${entry.id}/README.md';
      path =
          '${base.substring(0, base.lastIndexOf('/') + 1)}${value.replaceFirst(RegExp(r'^/+'), '')}';
    }
    if (path.contains('..') || path.contains('\\')) {
      throw const PluginMarketException('图片地址非法');
    }
    final assets = entry.images.where((asset) => asset.path == path);
    if (assets.isEmpty) throw const PluginMarketException('图片未在展示元数据中声明');
    final asset = assets.first;
    return _fetchDisplayAsset(root, asset, 2 * 1024 * 1024, 'image');
  }

  Future<Uint8List> fetchReadme(PluginCatalogEntry entry,
      {int limit = pluginSettingsLimit}) async {
    final asset = entry.readme;
    if (asset == null) throw const PluginMarketException('该插件没有展示用 README。');
    final root = catalogUrl.substring(0, catalogUrl.lastIndexOf('/') + 1);
    final bytes = await _fetchDisplayAsset(root, asset, limit, 'md');
    utf8.decode(bytes);
    return bytes;
  }

  Future<Uint8List> _fetchDisplayAsset(String root, PluginDisplayAsset asset,
      int limit, String extension) async {
    if (!_isSha256Hex(asset.sha256) ||
        asset.bytes <= 0 ||
        asset.bytes > limit) {
      throw const PluginMarketException('展示资源声明超过大小限制或摘要无效');
    }
    final key = '${asset.sha256}.$extension';
    final existing = _displayRequests[key];
    if (existing != null) return existing;
    final request = () async {
      await _ensurePluginsRoot();
      final cache = File(p.join(pluginsRoot, 'readme-cache', key));
      bool valid(Uint8List bytes) =>
          bytes.length == asset.bytes && _sha256(bytes) == asset.sha256;
      if (await cache.exists() &&
          await cache.length() <= limit &&
          !FileSystemEntity.isLinkSync(cache.path)) {
        final bytes = await cache.readAsBytes();
        if (valid(bytes)) return bytes;
      }
      final bytes = await _download('$root${asset.path}', limit);
      if (!valid(bytes)) throw const PluginMarketException('展示资源与市场目录声明不一致');
      try {
        await cache.parent.create(recursive: true);
        await _atomicWrite(cache, bytes);
      } catch (_) {/* 缓存失败不影响已通过校验的资源。 */}
      return bytes;
    }();
    _displayRequests[key] = request;
    try {
      return await request;
    } catch (_) {
      _displayRequests.remove(key);
      rethrow;
    }
  }

  void close() {
    _installations.watcher?.close();
    unawaited(_installations._changes.close());
    _client.close();
  }

  Future<List<PluginCatalogEntry>?> _readCatalogCache() async {
    final file = File(_catalogCachePath);
    try {
      if (!await file.exists()) return null;
      final stat = await file.stat();
      if (DateTime.now().difference(stat.modified) >
          const Duration(minutes: 15)) {
        return null;
      }
      if (await file.length() > pluginCatalogLimit) return null;
      return parseCatalog(await file.readAsBytes());
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List> _download(String url, int limit,
      {bool allowApi = false}) async {
    final parsed = Uri.tryParse(url);
    final candidates = (allowApi && parsed?.host == 'api.github.com'
            ? <String>[url]
            : _downloadCandidates(url))
        .where((value) {
      final uri = Uri.parse(value);
      return uri.scheme == 'https' &&
          _allowedDownloadHost(uri.host, allowApi: allowApi);
    }).toList();
    if (candidates.isEmpty) throw const PluginMarketException('没有可用的下载地址。');
    final complete = Completer<Uint8List>();
    var remaining = candidates.length;
    Object? lastError;
    Future<void> attempt(String candidate) async {
      try {
        final request = http.Request('GET', Uri.parse(candidate))
          ..followRedirects = false
          ..headers['User-Agent'] = 'WhaleGirl-Flutter-Launcher/0.1'
          ..headers['Accept'] = '*/*';
        final response =
            await _client.send(request).timeout(const Duration(seconds: 8));
        if (response.statusCode != 200) {
          await response.stream
              .drain<void>()
              .timeout(const Duration(seconds: 2));
          throw PluginMarketException('HTTP ${response.statusCode}');
        }
        final declared = response.contentLength;
        if (declared != null && declared > limit) {
          await response.stream.listen(null).cancel();
          throw const PluginMarketException('下载内容超过大小限制。');
        }
        final builder = BytesBuilder(copy: false);
        await for (final chunk
            in response.stream.timeout(const Duration(seconds: 8))) {
          if (complete.isCompleted) return;
          if (builder.length + chunk.length > limit) {
            throw const PluginMarketException('下载内容超过大小限制。');
          }
          builder.add(chunk);
        }
        if (!complete.isCompleted) complete.complete(builder.takeBytes());
      } catch (error) {
        lastError = error;
      } finally {
        remaining--;
        if (remaining == 0 && !complete.isCompleted) {
          complete.completeError(PluginMarketException('下载失败：$lastError'));
        }
      }
    }

    // 原站快速返回时不产生镜像请求；原站慢时不再逐站串行等待。
    final mirrorTimer = Timer(const Duration(milliseconds: 250), () {
      if (complete.isCompleted) return;
      for (final candidate in candidates.skip(1)) {
        unawaited(attempt(candidate));
      }
    });
    unawaited(attempt(candidates.first));
    try {
      return await complete.future.timeout(const Duration(seconds: 20));
    } finally {
      mirrorTimer.cancel();
    }
  }

  List<String> _downloadCandidates(String url) {
    final candidates = <String>[url];
    final uri = Uri.tryParse(url);
    if (uri != null &&
        uri.host == 'raw.githubusercontent.com' &&
        uri.pathSegments.length >= 4) {
      final owner = uri.pathSegments[0];
      final repo = uri.pathSegments[1];
      final branch = uri.pathSegments[2];
      final rest = uri.pathSegments.skip(3).join('/');
      candidates.add(
        'https://cdn.jsdelivr.net/gh/$owner/$repo@$branch/$rest',
      );
    }
    if (uri != null &&
        (uri.host == 'raw.githubusercontent.com' ||
            uri.host == 'github.com' ||
            uri.host == 'objects.githubusercontent.com')) {
      candidates.add('https://gh-proxy.com/$url');
      candidates.add('https://ghfast.top/$url');
    }
    return candidates.toSet().toList(growable: false);
  }

  bool _allowedDownloadHost(String host, {bool allowApi = false}) =>
      const <String>{
        'raw.githubusercontent.com',
        'github.com',
        'objects.githubusercontent.com',
        'cdn.jsdelivr.net',
        'gh-proxy.com',
        'ghfast.top',
      }.contains(host) ||
      (allowApi && host == 'api.github.com');

  Future<void> _ensurePluginsRoot() async {
    if (_pluginsRootResolved) return;
    final pending = _pluginsRootFuture;
    if (pending != null) return pending;
    final future = _resolvePluginsRoot();
    _pluginsRootFuture = future;
    try {
      await future;
    } finally {
      if (identical(_pluginsRootFuture, future)) _pluginsRootFuture = null;
    }
  }

  Future<void> _resolvePluginsRoot() async {
    if (_pluginsRootResolved) return;
    final preferred = preferredPluginsRoot;
    try {
      await _prepareWritableRoot(preferred);
      _pluginsRoot = preferred;
      _pluginsRootResolved = true;
      return;
    } on FileSystemException {
      final local = Platform.environment['LOCALAPPDATA'];
      final candidates = <String>[
        if (Platform.environment['WHALE_DATA_HOME'] case final value?
            when value.isNotEmpty)
          p.join(value, 'plugins'),
        if (Platform.environment['XDG_DATA_HOME'] case final value?
            when value.isNotEmpty)
          p.join(value, 'whale-girl', 'plugins'),
        if (local != null && local.isNotEmpty)
          p.join(local, 'WhaleGirlLauncher', 'data', 'plugins'),
        p.join(
          rootDirectory,
          'launcher_flutter',
          '.runtime',
          'data',
          'plugins',
        ),
      ];
      Object? lastError;
      for (final fallback in candidates) {
        try {
          await _prepareWritableRoot(fallback);
          _pluginsRoot = fallback;
          _pluginsRootResolved = true;
          return;
        } catch (error) {
          lastError = error;
        }
      }
      throw lastError ?? const PluginMarketException('没有可写的插件目录。');
    }
  }

  Future<void> _prepareWritableRoot(String path) async {
    await Directory(p.dirname(path)).create(recursive: true);
    if (FileSystemEntity.typeSync(path, followLinks: false) ==
        FileSystemEntityType.link) {
      throw const PluginMarketException('插件目录不能是符号链接。');
    }
    final directory = await Directory(path).create(recursive: true);
    final probe = File(
      p.join(
        directory.path,
        '.write-probe-${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    try {
      await probe.writeAsString('ok', flush: true);
    } finally {
      try {
        if (await probe.exists()) await probe.delete();
      } catch (_) {}
    }
  }

  String _zipPath(String id) {
    _requireId(id);
    return p.join(pluginsRoot, '$id.zip');
  }

  String _installPath(String id) {
    _requireId(id);
    return p.join(pluginsRoot, id);
  }

  void _requireId(String id) {
    if (!RegExp(r'^[a-z][a-z0-9-]{0,47}$').hasMatch(id)) {
      throw const PluginMarketException('插件 ID 无效。');
    }
  }

  static Future<bool> _isEnabled(
    PluginPackageBundle bundle,
    String installDir,
  ) async {
    final file = File(p.join(installDir, 'grant.json'));
    if (!await file.exists()) return false;
    try {
      if (await file.length() > 2 * pluginSettingsLimit) return false;
      final value = jsonDecode(await file.readAsString());
      if (value is! Map<String, dynamic> || value['enabled'] != true) {
        return false;
      }
      final manifest = bundle.manifest;
      final epoch = value['epoch'];
      final settings = value['settings'];
      if (epoch is! String || !_grantEpoch.hasMatch(epoch) ||
          settings is! Map<String, dynamic>) {
        return false;
      }
      _validateSettings(manifest, settings);
      final providers = value['approvedProviders'];
      final calls = value['approvedCalls'];
      final access = value.containsKey('approvedDataAccess')
          ? value['approvedDataAccess']
          : manifest.dataAccess.isEmpty
              ? const <String>[]
              : null;
      bool subset(Object? selected, Iterable<String> allowed) =>
          selected is List &&
          selected.toSet().length == selected.length &&
          selected.every((key) => key is String && allowed.contains(key));
      // Do not silently repair stale grants while listing installed plugins.
      // Saving a fresh selection is the only way to restore consent.
      return value['level'] == manifest.level &&
          value['fullAccess'] == manifest.requiresFullAccess &&
          value['nodeFullConfirmed'] == manifest.requiresFullAccess &&
          subset(providers, manifest.provides.keys) &&
          subset(calls, manifest.availableCalls) &&
          subset(access, manifest.dataAccess) &&
          value['chatConfirmed'] ==
              manifest.requiresChatAccessFor((providers as List).cast<String>()) &&
          value['packageHash'] == bundle.packageSha256 &&
          value['manifestHash'] == bundle.manifestSha256 &&
          value['entryHash'] == bundle.entrySha256;
    } catch (_) {
      return false;
    }
  }

  Future<void> _atomicWrite(File target, Uint8List bytes) async {
    if (FileSystemEntity.typeSync(target.path, followLinks: false) ==
        FileSystemEntityType.link) {
      throw PluginMarketException('拒绝写入符号链接：${target.path}');
    }
    await target.parent.create(recursive: true);
    final temporary = File(
      '${target.path}.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    try {
      await temporary.writeAsBytes(bytes, flush: true);
      try {
        await temporary.rename(target.path);
      } on FileSystemException {
        await target.writeAsBytes(bytes, flush: true);
      }
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }

  static bool _sameListing(PluginManifest a, PluginManifest b) {
    return _deepEquals(a.raw, b.raw);
  }

  static bool _safeArchivePath(String name) {
    if (name.isEmpty ||
        name.startsWith('/') ||
        name.contains('\\') ||
        name.contains('\u0000')) {
      return false;
    }
    final parts = name.split('/');
    return parts.every(
      (part) => part.isNotEmpty && part != '.' && part != '..',
    );
  }

  static String _sha256(List<int> bytes) => sha256.convert(bytes).toString();

  static String _uuidLike() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex =
        bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20, 32)}';
  }
}

bool _deepEquals(Object? left, Object? right) {
  if (identical(left, right)) return true;
  if (left is Map && right is Map) {
    if (left.length != right.length) return false;
    for (final key in left.keys) {
      if (!right.containsKey(key) || !_deepEquals(left[key], right[key])) {
        return false;
      }
    }
    return true;
  }
  if (left is List && right is List) {
    if (left.length != right.length) return false;
    for (var index = 0; index < left.length; index++) {
      if (!_deepEquals(left[index], right[index])) return false;
    }
    return true;
  }
  return left == right;
}

extension<T> on Iterable<T> {
  T? get firstOrNull {
    final iterator = this.iterator;
    return iterator.moveNext() ? iterator.current : null;
  }
}
