import 'dart:convert';

import '../../data/theme/launcher_theme_package.dart';

/// SDK 只返回主题自己创建的弹窗结果，不读取或改写已有业务弹窗。
class ThemeDialogRequest {
  const ThemeDialogRequest._(
      this.kind,
      this.variant,
      this.title,
      this.message,
      this.confirm,
      this.cancel,
      this.label,
      this.initial,
      this.maxLength,
      this.danger,
      this.style,
      this.actions);

  final String kind, variant, title, message, confirm, cancel, label, initial;
  final int maxLength;
  final bool danger;
  final LauncherDialogStyle style;
  final List<({String id, String label, String role})> actions;

  static const kinds = {'alert', 'confirm', 'prompt', 'choice'};

  static ThemeDialogRequest? parse(Map<Object?, Object?> data) {
    final kind = data['kind'];
    final danger = data['danger'] ?? false;
    final variant = data['variant'] ??
        (kind == 'confirm' && danger == true ? 'danger' : kind);
    const common = {'kind', 'variant', 'title', 'style', 'cancel'};
    final allowed = {
      ...common,
      if (kind != 'choice') 'confirm',
      if (kind == 'confirm') 'danger',
      if (kind == 'prompt') ...['label', 'initial', 'maxLength'] else 'message',
      if (kind == 'choice') 'actions'
    };
    if (kind is! String ||
        !kinds.contains(kind) ||
        !LauncherDialogStyle.acceptsVariant(variant) ||
        danger is! bool ||
        data.keys.any((key) => !allowed.contains(key)) ||
        utf8.encode(jsonEncode(data)).length > 24576) {
      return null;
    }

    bool label(Object? value, int limit) =>
        value is String &&
        value.trim().isNotEmpty &&
        value.length <= limit &&
        !RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]').hasMatch(value);
    if (!label(data['title'], 120) ||
        ['cancel', 'confirm']
            .any((name) => data.containsKey(name) && !label(data[name], 40))) {
      return null;
    }
    final message = data['message'] ?? '';
    final initial = data['initial'] ?? '';
    final max = data['maxLength'] ?? 160;
    if (message is! String ||
        message.length > 4096 ||
        initial is! String ||
        max is! int ||
        max < 1 ||
        max > 2048 ||
        initial.length > max ||
        kind == 'prompt' && !label(data['label'], 100)) {
      return null;
    }

    final actions = <({String id, String label, String role})>[];
    if (kind == 'choice') {
      final raw = data['actions'];
      if (raw is! List || raw.isEmpty || raw.length > 8) {
        return null;
      }
      for (final item in raw) {
        if (item is! Map ||
            item.keys.any((k) => !{'id', 'label', 'role'}.contains(k)) ||
            !LauncherDialogStyle.acceptsVariant(item['id']) ||
            !label(item['label'], 40) ||
            actions.any((a) => a.id == item['id'])) {
          return null;
        }
        final role = item['role'] ?? 'button';
        if (!{'button', 'confirm', 'danger'}.contains(role)) {
          return null;
        }
        actions.add((
          id: item['id'] as String,
          label: item['label'] as String,
          role: role as String
        ));
      }
    }
    final skin = data.containsKey('style')
        ? LauncherDialogStyle.parse(data['style'])
        : const LauncherDialogStyle();
    return ThemeDialogRequest._(
        kind,
        variant as String,
        data['title'] as String,
        message,
        data['confirm'] as String? ?? '确定',
        data['cancel'] as String? ?? '取消',
        data['label'] as String? ?? '',
        initial,
        max,
        danger,
        skin,
        List.unmodifiable(actions));
  }
}
