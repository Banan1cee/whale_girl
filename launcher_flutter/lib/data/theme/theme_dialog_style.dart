part of 'launcher_theme_package.dart';

const _themeControlRanges = <String, Map<String, List<num>>>{
  'checkbox': {
    'size': [12, 28],
    'radius': [0, 12],
    'gap': [2, 20]
  },
  'dropdown': {
    'height': [28, 72],
    'radius': [0, 28],
    'padding': [4, 24]
  },
  'slider': {
    'trackHeight': [2, 12],
    'thumbRadius': [6, 18]
  },
  'chip': {
    'height': [24, 48],
    'radius': [0, 24]
  },
  'switch': {
    'padding': [0, 16]
  },
  'progress': {
    'thickness': [1, 12],
    'radius': [0, 12]
  },
};

/// 这份字典也导出到离线开发工具和市场协议，三处对字段和范围使用同一约定。
final themeDialogContract = <String, dynamic>{
  'minAppVersion': '4.10.0',
  'routes': [
    'confirm',
    'danger',
    'prompt',
    'picker',
    'close',
    'contacts',
    'owners',
    'permissions',
    'pluginDisclaimer',
    'pluginChoice',
    'update',
    'announcement',
    'announcementCenter',
    'link',
    'bridgeScope',
    'bridgeContacts',
    'diagnostics',
    'moments',
    'momentsContacts',
    'delivery',
    'recognition',
    'stickerMeaning',
    'stickerMatch',
    'packExport',
    'packPreview',
    'menu',
    'alert',
    'editor',
    'commands',
    'choice'
  ],
  'style': {
    'surface': 'color',
    'border': 'color',
    'borderWidth': [0, 6],
    'corner': [0, 24],
    'padding': [0, 40],
    'surfaceEnd': 'color',
    'angle': [0, 360],
    'opacity': [0.72, 1],
    'blur': [0, 30],
    'shadow': 'color',
    'elevation': [0, 40],
    'shadowOpacity': [0, 0.85],
    'barrier': 'color',
    'barrierOpacity': [0, 0.95],
    'width': [240, 1680],
    'inset': [4, 72],
    'gap': [0, 36],
    'divider': 'color',
    'dividerWidth': [0, 6],
    'accent': 'color',
    'muted': 'color',
    'dangerColor': 'color',
    'position': [
      'center',
      'left',
      'right',
      'top',
      'bottom',
      'topLeft',
      'topRight',
      'bottomLeft',
      'bottomRight'
    ],
    'motion': [
      'none',
      'fade',
      'scale',
      'slideUp',
      'slideDown',
      'slideLeft',
      'slideRight'
    ],
    'duration': [0, 600],
    'layout': ['wrap', 'row', 'stack'],
    'actionGap': [0, 32],
    'actionAlign': ['start', 'center', 'end', 'spaceBetween', 'spaceAround'],
    'reverse': 'bool',
    'title': 'title',
    'body': 'body',
    'caption': 'font',
    'input': 'input',
    'header': 'box',
    'footer': 'box',
    'button': 'button',
    'confirm': 'button',
    'cancel': 'button',
    'danger': 'button',
    'labels': 'labels',
    'menu': 'menu',
    'borderStyle': ['solid', 'none', 'double', 'dashed', 'dotted'],
    'titleGap': [0, 40],
    'anchor': ['top', 'bottom', 'left', 'right'],
    'stripe': 'color',
    'stripeWidth': [0, 14],
    'bodyPadding': [0, 40],
    'actions': 'actions',
    'controls': 'controls'
  },
  'font': {
    'color': 'color',
    'family': ['Microsoft YaHei UI', 'Microsoft YaHei', 'Segoe UI', 'SimSun'],
    'size': [10, 32],
    'weight': [100, 200, 300, 400, 500, 600, 700, 800, 900],
    'lineHeight': [1, 2.2],
    'letterSpacing': [-1, 4],
    'align': ['start', 'center', 'end'],
    'italic': 'bool'
  },
  'box': {
    'surface': 'color',
    'border': 'color',
    'borderWidth': [0, 6],
    'corner': [0, 48],
    'padding': [0, 40]
  },
  'button': {
    'color': 'color',
    'family': ['Microsoft YaHei UI', 'Microsoft YaHei', 'Segoe UI', 'SimSun'],
    'size': [10, 32],
    'weight': [100, 200, 300, 400, 500, 600, 700, 800, 900],
    'lineHeight': [1, 2.2],
    'letterSpacing': [-1, 4],
    'align': ['start', 'center', 'end'],
    'italic': 'bool',
    'surface': 'color',
    'border': 'color',
    'borderWidth': [0, 6],
    'corner': [0, 48],
    'padding': [0, 40],
    'height': [24, 76],
    'minWidth': [0, 260],
    'hover': 'color',
    'pressed': 'color',
    'focus': 'color',
    'disabled': 'color',
    'disabledColor': 'color',
    'icon': [
      'none',
      'check',
      'close',
      'back',
      'next',
      'save',
      'edit',
      'trash',
      'info',
      'warning',
      'star',
      'heart',
      'add',
      'refresh',
      'bolt',
      'download',
      'settings',
      'palette',
      'search',
      'lock',
      'circle'
    ],
    'iconSize': [10, 28],
    'text': 'label',
    'iconColor': 'color',
    'iconPosition': ['start', 'end'],
    'borderStyle': ['solid', 'none', 'double', 'dashed', 'dotted']
  },
  'title': {
    'color': 'color',
    'family': ['Microsoft YaHei UI', 'Microsoft YaHei', 'Segoe UI', 'SimSun'],
    'size': [10, 32],
    'weight': [100, 200, 300, 400, 500, 600, 700, 800, 900],
    'lineHeight': [1, 2.2],
    'letterSpacing': [-1, 4],
    'align': ['start', 'center', 'end'],
    'italic': 'bool',
    'text': 'titleText',
    'icon': [
      'none',
      'check',
      'close',
      'back',
      'next',
      'save',
      'edit',
      'trash',
      'info',
      'warning',
      'star',
      'heart',
      'add',
      'refresh',
      'bolt',
      'download',
      'settings',
      'palette',
      'search',
      'lock',
      'circle'
    ],
    'iconSize': [10, 44],
    'iconColor': 'color'
  },
  'body': {
    'color': 'color',
    'family': ['Microsoft YaHei UI', 'Microsoft YaHei', 'Segoe UI', 'SimSun'],
    'size': [10, 32],
    'weight': [100, 200, 300, 400, 500, 600, 700, 800, 900],
    'lineHeight': [1, 2.2],
    'letterSpacing': [-1, 4],
    'align': ['start', 'center', 'end'],
    'italic': 'bool',
    'text': 'bodyText'
  },
  'input': {
    'color': 'color',
    'family': ['Microsoft YaHei UI', 'Microsoft YaHei', 'Segoe UI', 'SimSun'],
    'size': [10, 32],
    'weight': [100, 200, 300, 400, 500, 600, 700, 800, 900],
    'lineHeight': [1, 2.2],
    'letterSpacing': [-1, 4],
    'align': ['start', 'center', 'end'],
    'italic': 'bool',
    'surface': 'color',
    'border': 'color',
    'borderWidth': [0, 6],
    'corner': [0, 48],
    'padding': [0, 40],
    'height': [32, 76],
    'hint': 'color',
    'focus': 'color',
    'cursor': 'color',
    'label': 'color'
  },
  'menu': {
    'surface': 'color',
    'border': 'color',
    'borderWidth': [0, 6],
    'corner': [0, 48],
    'padding': [0, 40],
    'color': 'color',
    'family': ['Microsoft YaHei UI', 'Microsoft YaHei', 'Segoe UI', 'SimSun'],
    'size': [10, 32],
    'weight': [100, 200, 300, 400, 500, 600, 700, 800, 900],
    'lineHeight': [1, 2.2],
    'letterSpacing': [-1, 4],
    'align': ['start', 'center', 'end'],
    'italic': 'bool',
    'hover': 'color',
    'selected': 'color',
    'shadow': 'color',
    'elevation': [0, 40]
  },
  'overrides': ['variants', 'byTitle', 'dark'],
  'controls': {for (final key in _themeControlRanges.keys) key: key},
  for (final entry in _themeControlRanges.entries)
    entry.key: {
      ...entry.value,
      if (entry.key == 'checkbox') 'style': ['box', 'switch'],
      if (entry.key == 'switch') 'tapTarget': ['shrink', 'padded']
    }
};

typedef DialogMap = Map<String, dynamic>;

/// 样式只包含 JSON 值。运行时不接收 URL、HTML、脚本或替换宿主回调的参数。
class LauncherDialogStyle {
  const LauncherDialogStyle([this.values = const {}]);
  final DialogMap values;
  bool get isEmpty => values.isEmpty;
  bool has(String key) => values.containsKey(key);
  double number(String key, double fallback) =>
      (values[key] as num?)?.toDouble() ?? fallback;
  String string(String key, [String fallback = '']) =>
      values[key] as String? ?? fallback;
  bool flag(String key) => values[key] == true;
  Color? color(String key) {
    final hex = values[key] as String?;
    return hex == null
        ? null
        : LauncherThemePackage._parseHex(hex, 'dialog.$key');
  }

  LauncherDialogStyle group(String key) =>
      LauncherDialogStyle(values[key] as DialogMap? ?? const {});

  static final _variant = RegExp(r'^[a-zA-Z][a-zA-Z0-9_.-]{0,63}$');
  static bool acceptsVariant(Object? id) =>
      id is String && _variant.hasMatch(id);
  static bool _label(Object? value, int max) =>
      value is String &&
      value.trim().isNotEmpty &&
      value.length <= max &&
      !RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]').hasMatch(value);
  static Never _invalid(String where) =>
      throw LauncherThemeException('$where 的弹窗样式无效。');
  static DialogMap _checked(Object? value, String group, String path,
      {bool dark = false, bool variants = false}) {
    if (value is! Map) _invalid(path);
    final rules = themeDialogContract[group] as Map;
    final out = <String, dynamic>{};
    for (final pair in value.entries) {
      final k = pair.key;
      final v = pair.value;
      if (k is! String) _invalid(path);
      final here = '$path.$k';
      if (k == 'dark' && dark) {
        out[k] = _checked(v, 'style', here, variants: true);
      } else if ((k == 'variants' || k == 'byTitle') && variants) {
        if (v is! Map || v.length > 64) _invalid(here);
        final variantsOut = <String, dynamic>{};
        for (final id in v.keys) {
          if (!(k == 'variants' ? acceptsVariant(id) : _label(id, 120))) {
            _invalid(here);
          }
          variantsOut[id as String] = _checked(v[id], 'style', '$here.$id');
        }
        out[k] = DialogMap.unmodifiable(variantsOut);
      } else {
        final rule = rules[k];
        if (rule == null) _invalid(here);
        if (rule is String && themeDialogContract[rule] is Map) {
          out[k] = _checked(v, rule, here);
          continue;
        }
        if (rule == 'actions') {
          if (v is! Map ||
              v.length > 64 ||
              v.keys.any((key) => !_label(key, 120))) {
            _invalid(here);
          }
          out[k] = DialogMap.unmodifiable({
            for (final key in v.keys)
              key as String: _checked(v[key], 'button', '$here.$key')
          });
          continue;
        }
        if (rule == 'labels') {
          if (v is! Map ||
              v.length > 96 ||
              v.entries
                  .any((p) => !_label(p.key, 120) || !_label(p.value, 160))) {
            _invalid(here);
          }
          out[k] = DialogMap.unmodifiable(v);
          continue;
        }
        if (rule == 'color') {
          if (v is! String ||
              !RegExp(r'^#?(?:[a-fA-F0-9]{6}|[a-fA-F0-9]{8})$')
                  .hasMatch(v.trim())) {
            _invalid(here);
          }
          out[k] = LauncherThemePackage.toHex(
              LauncherThemePackage._parseHex(v, here));
          continue;
        }
        final valid = switch (rule) {
          'bool' => v is bool,
          'label' => _label(v, 40),
          'titleText' => _label(v, 120),
          'bodyText' => _label(v, 512),
          [num min, num max] => v is num &&
              v.isFinite &&
              v >= min &&
              v <= max &&
              (!{'duration', 'corner'}.contains(k) || v == v.toInt()),
          List<dynamic> options => options.contains(v),
          _ => false,
        };
        if (!valid) {
          _invalid(here);
        }
        out[k] = v;
      }
    }
    return DialogMap.unmodifiable(out);
  }

  factory LauncherDialogStyle.parse(Object? data) {
    final result = LauncherDialogStyle(
        _checked(data, 'style', 'dialog', dark: true, variants: true));
    result.checkContrast();
    return result;
  }

  static DialogMap _merge(DialogMap base, DialogMap overrides) {
    if (overrides.isEmpty) return base;
    if (base.isEmpty) return overrides;
    return DialogMap.unmodifiable(<String, dynamic>{
      ...base,
      for (final k in overrides.keys)
        k: base[k] is DialogMap && overrides[k] is DialogMap
            ? _merge(base[k] as DialogMap, overrides[k] as DialogMap)
            : overrides[k],
    });
  }

  LauncherDialogStyle merge(LauncherDialogStyle next) =>
      LauncherDialogStyle(_merge(values, next.values));

  LauncherDialogStyle resolve(String id, {required bool dark, String? title}) {
    if (isEmpty) return this;
    final night = dark ? group('dark') : const LauncherDialogStyle();
    final variant = group('variants').group(id);
    final base = _merge(values, night.values);
    // 子组逐字段合并，修改暗色按钮文字不应丢掉按钮的原始布局。
    final resolved = LauncherDialogStyle(DialogMap.unmodifiable({...base}
          ..remove('dark')
          ..remove('byTitle')
          ..remove('variants')))
        .merge(variant)
        .merge(night.group('variants').group(id));
    if (title == null) return resolved;
    return resolved
        .merge(group('byTitle').group(title))
        .merge(night.group('byTitle').group(title));
  }

  void checkContrast() {
    if (isEmpty) return;
    final ids = {
      '',
      ...group('variants').values.keys,
      ...group('dark').group('variants').values.keys
    };
    final titles = {
      ...group('byTitle').values.keys,
      ...group('dark').group('byTitle').values.keys
    };
    for (final night in [false, true]) {
      for (final (id, title) in [
        for (final id in ids) (id, null),
        for (final title in titles) ('', title),
      ]) {
        final skin = resolve(id, dark: night, title: title);
        void check(Color? text, Color? surface, String field) {
          if (text != null &&
              surface != null &&
              contrastRatio(text, surface) <
                  LauncherThemePackage.textContrast) {
            throw LauncherThemeException('弹窗 $id 的 $field 文字与背景对比度不足。');
          }
        }

        for (final entry in skin.group('actions').values.keys) {
          final action = skin.group('actions').group(entry);
          check(
              action.color('color'), action.color('surface'), 'actions.$entry');
        }
        final surface = skin.color('surface');
        final body = skin.group('body').color('color');
        check(body, surface, 'body');
        check(body, skin.color('surfaceEnd'), 'body');
        check(skin.group('title').color('color'),
            skin.group('header').color('surface') ?? surface, 'title');
        for (final name in [
          'button',
          'confirm',
          'cancel',
          'danger',
          'input',
          'menu'
        ]) {
          final style = {'confirm', 'cancel', 'danger'}.contains(name)
              ? skin.group('button').merge(skin.group(name))
              : skin.group(name);
          check(style.color('color'), style.color('surface'), name);
        }
      }
    }
  }
}

/// 只对当前主题实例有效。脚本崩溃、恢复原版或切换主题后不能留下全局样式。
class LauncherDialogPreferences {
  const LauncherDialogPreferences(
      {this.dark,
      this.still = false,
      this.solid = false,
      this.style = const LauncherDialogStyle()});
  final bool? dark;
  final bool still, solid;
  final LauncherDialogStyle style;

  factory LauncherDialogPreferences.parse(Map<Object?, Object?> data) {
    if (data.keys
            .any((key) => !{'dark', 'solid', 'still', 'style'}.contains(key)) ||
        ['dark', 'solid', 'still']
            .any((k) => data.containsKey(k) && data[k] is! bool) ||
        jsonEncode(data).length > 16384) {
      throw const LauncherThemeException('弹窗偏好无效。');
    }
    return LauncherDialogPreferences(
        dark: data['dark'] as bool?,
        solid: data['solid'] == true,
        still: data['still'] == true,
        style: data.containsKey('style')
            ? LauncherDialogStyle.parse(data['style'])
            : const LauncherDialogStyle());
  }
}
