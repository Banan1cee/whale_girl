/// WPF PluginSettingFormats-compatible scalar normalization.
String normalizePluginSettingString(String format, String text) {
  String clock(String raw, {bool end = false}) {
    final value = raw.trim().replaceAll('：', ':');
    if (end && value == '24:00') return value;
    final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(value);
    if (match == null) throw const FormatException('时间要填 24 小时制，如 23:00');
    final hour = int.parse(match[1]!);
    final minute = int.parse(match[2]!);
    if (hour > 23 || minute > 59) throw const FormatException('时间超出范围');
    return '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';
  }

  switch (format) {
    case 'color':
      final raw = text.trim();
      if (!RegExp(r'^#?[0-9a-fA-F]{6}$').hasMatch(raw)) {
        throw const FormatException('颜色需为 #RRGGBB');
      }
      return (raw.startsWith('#') ? raw : '#$raw').toUpperCase();
    case 'time':
      return clock(text);
    case 'ranges':
      final lines = <String>[];
      for (final line in text.split(RegExp(r'[\r\n，,;；]'))) {
        final raw = line
            .replaceAll(RegExp(r'[~～—–－到至]'), '-')
            .replaceAll(RegExp(r'\s+'), '');
        if (raw.isEmpty) continue;
        final parts = raw.split('-');
        if (parts.length != 2) {
          throw const FormatException('时段要填 09:00-12:00，每行一个');
        }
        lines.add('${clock(parts[0])}-${clock(parts[1], end: true)}');
      }
      return lines.join('\n');
    default:
      return text;
  }
}
