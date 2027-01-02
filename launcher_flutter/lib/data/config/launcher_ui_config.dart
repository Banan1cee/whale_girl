import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

class LauncherUiConfig {
  const LauncherUiConfig({
    this.theme = 'dark',
    this.backdrop = '',
    this.backdropBlur = 12,
    this.backdropOpacity = 0.88,
    this.surfaceOpacity = 0.45,
    this.backdropFit = 'fill',
    this.monet = true,
    this.textHalo = true,
    this.accentColor = '',
    this.tintColor = '',
    this.textColor = '',
  });

  final String theme;
  final String backdrop;
  final double backdropBlur;
  final double backdropOpacity;
  final double surfaceOpacity;
  final String backdropFit;
  final bool monet;
  final bool textHalo;
  final String accentColor;
  final String tintColor;
  final String textColor;

  bool get isDark => theme != 'light';

  factory LauncherUiConfig.fromJson(Map<String, dynamic> json) {
    double number(String key, double fallback) {
      final value = json[key];
      return value is num ? value.toDouble() : fallback;
    }

    bool boolean(String key, bool fallback) {
      final value = json[key];
      return value is bool ? value : fallback;
    }

    String text(String key, String fallback) {
      final value = json[key];
      return value is String ? value : fallback;
    }

    return LauncherUiConfig(
      theme: text('theme', 'dark').toLowerCase() == 'light' ? 'light' : 'dark',
      backdrop: text('backdrop', ''),
      backdropBlur: number('backdropBlur', 12).clamp(0, 40),
      backdropOpacity: number('backdropOpacity', 0.88).clamp(0, 1),
      surfaceOpacity: number('surfaceOpacity', 0.45).clamp(0, 1),
      backdropFit: text('backdropFit', 'fill'),
      monet: boolean('monet', true),
      textHalo: boolean('textHalo', true),
      accentColor: text('accentColor', ''),
      tintColor: text('tintColor', ''),
      textColor: text('textColor', ''),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'theme': theme,
        'backdrop': backdrop,
        'backdropBlur': backdropBlur,
        'backdropOpacity': backdropOpacity,
        'surfaceOpacity': surfaceOpacity,
        'backdropFit': backdropFit,
        'monet': monet,
        'textHalo': textHalo,
        'accentColor': accentColor,
        'tintColor': tintColor,
        'textColor': textColor,
      };

  LauncherUiConfig copyWith({
    String? theme,
    String? backdrop,
    double? backdropBlur,
    double? backdropOpacity,
    double? surfaceOpacity,
    String? backdropFit,
    bool? monet,
    bool? textHalo,
    String? accentColor,
    String? tintColor,
    String? textColor,
  }) {
    return LauncherUiConfig(
      theme: theme ?? this.theme,
      backdrop: backdrop ?? this.backdrop,
      backdropBlur: backdropBlur ?? this.backdropBlur,
      backdropOpacity: backdropOpacity ?? this.backdropOpacity,
      surfaceOpacity: surfaceOpacity ?? this.surfaceOpacity,
      backdropFit: backdropFit ?? this.backdropFit,
      monet: monet ?? this.monet,
      textHalo: textHalo ?? this.textHalo,
      accentColor: accentColor ?? this.accentColor,
      tintColor: tintColor ?? this.tintColor,
      textColor: textColor ?? this.textColor,
    );
  }
}

/// Reads the existing WPF JSON file without introducing a new configuration
/// format. Unknown keys are intentionally preserved on write.
class LauncherUiConfigStore {
  LauncherUiConfigStore(this.path);

  final String path;

  String get _fallbackPath => p.join(
        Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path,
        'WhaleGirlLauncher',
        'launcher-ui.json',
      );
  String get _workspaceFallbackPath =>
      p.join(Directory.current.path, '.runtime', 'launcher-ui.json');

  Future<LauncherUiConfig> load() async {
    try {
      final preferred = File(path);
      var file = preferred;
      if (!Platform.isLinux) {
        if (!await file.exists()) file = File(_fallbackPath);
        if (!await file.exists()) file = File(_workspaceFallbackPath);
      }
      if (!await file.exists()) return const LauncherUiConfig();
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) return const LauncherUiConfig();
      return LauncherUiConfig.fromJson(decoded);
    } catch (_) {
      return const LauncherUiConfig();
    }
  }

  Future<void> save(LauncherUiConfig config) async {
    var file = File(path);
    Map<String, dynamic> original = <String, dynamic>{};
    try {
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map<String, dynamic>) original = decoded;
      }
    } catch (_) {
      original = <String, dynamic>{};
    }
    original.addAll(config.toJson());
    const encoder = JsonEncoder.withIndent('  ');
    final content = '${encoder.convert(original)}\n';
    try {
      await file.parent.create(recursive: true);
      await file.writeAsString(content, flush: true);
    } on FileSystemException {
      if (Platform.isLinux) rethrow;
      file = File(_fallbackPath);
      try {
        await file.parent.create(recursive: true);
        await file.writeAsString(content, flush: true);
      } on FileSystemException {
        file = File(_workspaceFallbackPath);
        await file.parent.create(recursive: true);
        await file.writeAsString(content, flush: true);
      }
    }
  }

  static Future<String> findWorkspaceRoot({String? start}) async {
    var current = Directory(p.normalize(start ?? Directory.current.path));
    for (var depth = 0; depth < 8; depth++) {
      final candidates = <String>[
        p.join(current.path, 'data', 'launcher-ui.json'),
        p.join(current.path, 'launcher_flutter', 'pubspec.yaml'),
        p.join(current.path, 'launcher', 'MainWindow.xaml'),
      ];
      for (final candidate in candidates) {
        if (await File(candidate).exists()) return current.path;
      }
      final parent = current.parent;
      if (parent.path == current.path) break;
      current = parent;
    }
    return Directory.current.path;
  }
}
