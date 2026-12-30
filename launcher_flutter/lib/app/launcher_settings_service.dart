import 'dart:convert';
import 'package:flutter/services.dart' show rootBundle;
import '../data/config/settings_schema.dart';
import '../data/api/launcher_api.dart';

/// Host-owned settings writes. Pages provide validated domain fields; this
/// service preserves the API ordering for mixed settings/config groups.
class LauncherSettingsService {
  LauncherSettingsService(this.api);

  final LauncherApi api;

  static LauncherSettingsSchema? _schema;
  static Future<LauncherSettingsSchema>? _loading;

  /// All editors and the public catalog share one bundled, immutable schema.
  /// Keep the parsed value rather than a completed future from a different
  /// caller's async zone. A read failure may be retried.
  static Future<LauncherSettingsSchema> loadSchema() {
    final loaded = _schema;
    if (loaded != null) return Future.value(loaded);
    return _loading ??= rootBundle
        .loadString('assets/config/windows-settings.json')
        .then((raw) => _schema = LauncherSettingsSchema.fromJson(
            jsonDecode(raw) as Map<String, dynamic>))
        .whenComplete(() {
      _loading = null;
    });
  }

  Future<void> saveGroup({
    Map<String, dynamic> settings = const <String, dynamic>{},
    Map<String, dynamic> configPatch = const <String, dynamic>{},
  }) async {
    if (settings.isNotEmpty) await api.saveSettings(settings);
    if (configPatch.isNotEmpty) await api.patchConfig(configPatch);
  }

  Future<Map<String, dynamic>> reset(List<String> paths) =>
      api.resetConfig(paths);
  Future<Map<String, dynamic>> testChat() => api.testSettings();
  Future<Map<String, dynamic>> testVision(Map<String, dynamic> body) =>
      api.testVision(body);
  Future<Map<String, dynamic>> testService(
          String name, Map<String, dynamic> body) =>
      api.testService(name, body);
  Future<void> clearAdminSecret() async {
    await api.clearSecrets(const ['admin.spell']);
  }
}
