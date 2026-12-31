import '../launcher_settings_service.dart';
import '../../data/config/settings_schema.dart';

/// Field paths are schema IDs, never HTTP paths. New schema fields default to
/// native editing until their value type has been reviewed for disclosure.
class ThemeSettingsFields {
  ThemeSettingsFields._(this.schema);
  final LauncherSettingsSchema schema;
  static ThemeSettingsFields? _cache;
  static Future<ThemeSettingsFields> load() async => _cache ??=
      ThemeSettingsFields._(await LauncherSettingsService.loadSchema());

  static const _direct = <String>{
    'deepseek.temperature',
    'deepseek.maxTokens',
    'deepseek.frequencyPenalty',
    'deepseek.presencePenalty',
    'deepseek.timeoutMs',
    'vision.timeoutMs',
    'voice.enabled',
    'voice.timeoutMs',
    'voice.maxSeconds',
    'websearch.api.enabled',
    'websearch.api.followChat',
    'websearch.zhihu.dailyLimit',
    'group.freeChatChance',
    'group.cooldownSec',
    'group.maxRepliesPerMinute',
    'group.masterAlwaysReply',
    'group.engagedMinutes',
    'group.silentMinutes',
    'chat.messageSettleMs',
    'chat.groupMaxBatchWaitMs',
    'wechat.staleAfterSec',
    'wechat.pipelineWorkers',
    'wechat.pipelineQueueLimit',
    'websearch.timeoutMs',
    'links.enabled',
    'links.timeoutMs',
    'links.cacheMinutes',
    'features.envContext',
    'features.relations',
    'features.groupAddressGuard',
    'features.memorySnapshot',
    'memory.dialogueBudget',
  };

  static String featureFor(SettingsGroupSpec g) =>
      g.id == 'appearance' ? 'themes.builtin' : 'settings.${g.id}';

  late final Map<String, SettingsFieldSpec> fields = {
    for (final g in schema.groups)
      for (final f in g.fields) f.path: f,
  };
  late final Map<String, String> targets = {
    for (final g in schema.groups)
      for (final f in g.fields) f.path: featureFor(g),
  };
  bool _safe(SettingsFieldSpec f) =>
      _direct.contains(f.path) &&
      f.interfaceKind == 'config-patch' &&
      f.requestPath == 'patch.${f.path}' &&
      f.readPath == 'config.${f.path}' &&
      (f.numeric || f.kind == 'bool');

  List<Map<String, Object?>> describe() => [
        for (final f in fields.values)
          {
            'path': f.path,
            'feature': targets[f.path],
            'kind': f.kind,
            'label': f.label,
            'unit': f.unit,
            'direct': _safe(f),
            if (f.hint.isNotEmpty) 'hint': f.hint,
            if (f.visibleWhen != null) 'visibleWhen': f.visibleWhen,
            if (f.numeric) ...{
              'min': f.inputMin ?? f.min,
              'max': f.kind == 'sliderInput' ? f.inputMax : f.inputMax ?? f.max,
              'step': f.step,
              'integer': f.isInteger,
            },
            if (f.options.isNotEmpty)
              'options': [
                for (final o in f.options) {'label': o.label, 'value': o.value}
              ],
          }
      ];

  bool _valid(SettingsFieldSpec f, Object? value) {
    if (f.kind == 'bool') return value is bool;
    if (value is! num || !value.isFinite || (f.isInteger && value % 1 != 0)) {
      return false;
    }
    final min = f.inputMin ?? f.min;
    final max = f.kind == 'sliderInput' ? f.inputMax : f.inputMax ?? f.max;
    return (min == null || value >= min) &&
        (max == null || value <= max) &&
        value.abs() <= 9007199254740991;
  }

  bool accepts(Object? key) {
    final field = fields[key];
    return field != null && _safe(field);
  }

  Map<String, Object?>? patch(Object? value) {
    if (value is! Map || value.isEmpty || value.length > _direct.length) {
      return null;
    }
    final output = <String, Object?>{};
    for (final e in value.entries) {
      final field = fields[e.key];
      if (field == null || !_safe(field) || !_valid(field, e.value)) {
        return null;
      }
      output[field.path] = e.value;
    }
    return Map.unmodifiable(output);
  }

  Map<String, Object?> extract(
      List<String> paths, Map<String, dynamic> config) {
    final result = <String, Object?>{};
    for (final path in paths) {
      final f = fields[path];
      if (f == null || !_safe(f)) continue;
      Object? value = config;
      for (final key in f.readPath.split('.')) {
        value = value is Map ? value[key] : null;
      }
      result[path] = _valid(f, value) ? value : null;
    }
    return result;
  }

  Map<String, String> describePatch(Map<String, Object?> patch) => {
        for (final e in patch.entries)
          e.key:
              '${fields[e.key]!.label}  →  ${e.value is bool ? (e.value == true ? "开启" : "关闭") : e.value}${fields[e.key]!.unit}'
      };
}
