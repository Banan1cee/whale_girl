import 'dart:convert';
import 'plugin_setting_formats.dart';

/// Validate the data snapshot without inserting defaults or dropping unknown
/// fields. Optional missing values must remain absent, as in the WPF editor.
void validatePluginSettings(Map<String, dynamic> schema, Object? value,
    [String path = '设置']) {
  Never invalid(String reason) => throw FormatException('$path：$reason');
  final type = schema['type'];
  final valid = switch (type) {
    'object' => value is Map<String, dynamic>,
    'array' => value is List,
    'string' => value is String,
    'boolean' => value is bool,
    'integer' =>
      value is num && value.isFinite && value == value.roundToDouble(),
    'number' => value is num && value.isFinite,
    _ => false,
  };
  if (!valid) invalid('类型必须为 $type');
  final choices = schema['enum'];
  if (choices is List &&
      !choices.any((item) => jsonEncode(item) == jsonEncode(value))) {
    invalid('值不在允许的选项中');
  }
  if (value is num) {
    if (schema['minimum'] is num && value < (schema['minimum'] as num)) {
      invalid('小于最小值 ${schema['minimum']}');
    }
    if (schema['maximum'] is num && value > (schema['maximum'] as num)) {
      invalid('超过最大值 ${schema['maximum']}');
    }
  }
  if (value is String) {
    if (schema['format'] == 'color' &&
        !RegExp(r'^#?[0-9a-fA-F]{6}$').hasMatch(value.trim())) {
      invalid('颜色需为 #RRGGBB');
    }
    if ({'time', 'ranges'}.contains(schema['format'])) {
      try {
        normalizePluginSettingString(schema['format'] as String, value);
      } on FormatException catch (error) {
        invalid(error.message);
      }
    }
    final length = value.runes.length;
    if (schema['minLength'] is num && length < (schema['minLength'] as num)) {
      invalid('文字过短，至少 ${schema['minLength']} 个字符');
    }
    if (schema['maxLength'] is num && length > (schema['maxLength'] as num)) {
      invalid('文字过长，最多 ${schema['maxLength']} 个字符');
    }
  }
  if (value is List) {
    if (schema['minItems'] is num &&
        value.length < (schema['minItems'] as num)) {
      invalid('条目过少，至少 ${schema['minItems']} 项');
    }
    if (schema['maxItems'] is num &&
        value.length > (schema['maxItems'] as num)) {
      invalid('条目过多，最多 ${schema['maxItems']} 项');
    }
    final itemSchema = schema['items'];
    if (itemSchema is Map<String, dynamic>) {
      for (var i = 0; i < value.length; i++) {
        validatePluginSettings(itemSchema, value[i], '$path[$i]');
      }
    }
  }
  if (value is Map<String, dynamic>) {
    final properties = schema['properties'] is Map<String, dynamic>
        ? schema['properties'] as Map<String, dynamic>
        : <String, dynamic>{};
    final required = schema['required'];
    if (required is List) {
      for (final name in required) {
        if (!value.containsKey(name)) invalid('缺少必填字段 $name');
      }
    }
    for (final entry in value.entries) {
      final field = properties[entry.key];
      if (field is Map<String, dynamic>) {
        validatePluginSettings(field, entry.value, '$path.${entry.key}');
      } else if (schema['additionalProperties'] == false) {
        invalid('不允许字段 ${entry.key}');
      }
    }
  }
}
