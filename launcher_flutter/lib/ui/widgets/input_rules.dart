import 'package:material_ui/material_ui.dart' show TextEditingController;

/// 提示和提交共用同一份规则。错误信息只含字段名和范围，避免暴露口令。
typedef InputRule = String? Function(String text);
typedef InputRules = Map<TextEditingController, InputRule>;

InputRule numberRule(String label, num? min, num? max,
    {bool integer = true, bool positive = false}) {
  return (text) {
    final value = integer
        ? int.tryParse(text.trim(), radix: 10)
        : double.tryParse(text.trim());
    // 配置以 JSON 交给 Node，超过安全整数范围会被舍入。
    if (integer && value != null && value.abs() > 9007199254740991) {
      return '$label超出可精确保存的整数范围';
    }
    if (value != null &&
        value.isFinite &&
        (!positive || value > 0) &&
        (min == null || value >= min) &&
        (max == null || value <= max)) {
      return null;
    }
    final type = integer ? '整数' : '数字';
    if (min != null && max != null) return '$label应为 $min～$max 之间的$type';
    if (min != null) return '$label应为不小于 $min 的$type';
    if (max != null) return '$label应为不大于 $max 的$type';
    return positive ? '$label应为大于 0 的$type' : '$label应为有效$type';
  };
}

InputRule lengthRule(String label, int max, {bool codePoints = false}) {
  return (text) {
    final value = text.trim();
    // Node 部分接口按 JS 字符串长度裁剪，Python 接口按 Unicode 码点计数。
    final length = codePoints ? value.runes.length : value.length;
    return length > max ? '$label最多 $max 个字符' : null;
  };
}

InputRule listRule(String label, int count, int length, Pattern separator) {
  return (text) {
    final items =
        text.split(separator).map((s) => s.trim()).where((s) => s.isNotEmpty);
    if (items.length > count) return '$label最多 $count 项';
    if (items.any((item) => item.length > length)) {
      return '$label每项最多 $length 个字符';
    }
    return null;
  };
}

void checkInputs(InputRules rules) {
  for (final entry in rules.entries) {
    final error = entry.value(entry.key.text);
    if (error != null) throw FormatException(error);
  }
}

final _clock = RegExp(r'^(?:[01]?\d|2[0-3])[:：][0-5]\d$');

String? clockError(String text) =>
    _clock.hasMatch(text.replaceAll(RegExp(r'\s+'), ''))
        ? null
        : '请填写 24 小时制时间，如 23:00';

InputRule windowsRule(Pattern separator) => (text) {
      for (final item in text.split(separator)) {
        if (item.trim().isEmpty) continue;
        final parts =
            item.replaceAll(RegExp(r'\s+'), '').split(RegExp(r'[-~～—–－到至]'));
        if (parts.length != 2 ||
            !_clock.hasMatch(parts.first) ||
            !(_clock.hasMatch(parts.last) ||
                RegExp(r'^24[:：]00$').hasMatch(parts.last))) {
          return '请填写有效时段，如 09:00-12:00，24:00 只能用于结束时间';
        }
      }
      return null;
    };

String? colorError(String text) {
  final color = text.trim();
  if (color.isEmpty ||
      RegExp(r'^#?(?:[a-fA-F0-9]{6}|[a-fA-F0-9]{8})$').hasMatch(color)) {
    return null;
  }
  return '请填写 6 位或 8 位十六进制颜色，留空使用默认值';
}
