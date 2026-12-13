class LauncherSettingsSchema {
  const LauncherSettingsSchema({
    required this.groups,
    required this.behaviors,
    required this.actions,
  });

  final List<SettingsGroupSpec> groups;
  final List<Map<String, dynamic>> behaviors;
  final List<Map<String, dynamic>> actions;

  SettingsGroupSpec? group(String id) {
    for (final group in groups) {
      if (group.id == id) return group;
    }
    return null;
  }

  List<SettingsGroupSpec> groupsInSection(String section) =>
      groups.where((group) => group.section == section).toList(growable: false);

  factory LauncherSettingsSchema.fromJson(Map<String, dynamic> json) {
    return LauncherSettingsSchema(
      groups: _maps(json['groups'])
          .map(SettingsGroupSpec.fromJson)
          .toList(growable: false),
      behaviors: _maps(json['behaviors']),
      actions: _maps(json['actions']),
    );
  }

  static List<Map<String, dynamic>> _maps(Object? value) {
    if (value is! List) return const <Map<String, dynamic>>[];
    return value
        .whereType<Map<dynamic, dynamic>>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList(growable: false);
  }
}

class SettingsGroupSpec {
  const SettingsGroupSpec({
    required this.id,
    required this.section,
    required this.title,
    required this.note,
    required this.layout,
    required this.saveMode,
    required this.fields,
  });

  final String id;
  final String section;
  final String title;
  final String note;
  final String layout;
  final String saveMode;
  final List<SettingsFieldSpec> fields;

  factory SettingsGroupSpec.fromJson(Map<String, dynamic> json) {
    final fields = json['fields'];
    return SettingsGroupSpec(
      id: _text(json['id']),
      section: _text(json['section']),
      title: _text(json['title']),
      note: _text(json['note']),
      layout: _text(json['layout']),
      saveMode: _text(json['saveMode']),
      fields: fields is List
          ? fields
              .whereType<Map<dynamic, dynamic>>()
              .map(
                (item) => SettingsFieldSpec.fromJson(
                  Map<String, dynamic>.from(item),
                ),
              )
              .toList(growable: false)
          : const <SettingsFieldSpec>[],
    );
  }
}

class SettingsOptionSpec {
  const SettingsOptionSpec({required this.value, required this.label});

  final String value;
  final String label;
}

class SettingsFieldSpec {
  const SettingsFieldSpec({
    required this.path,
    required this.label,
    required this.kind,
    required this.hint,
    required this.min,
    required this.max,
    required this.step,
    required this.options,
    required this.unit,
    required this.isInteger,
    required this.inputMin,
    required this.inputMax,
    required this.interfaceKind,
    required this.readPath,
    required this.requestPath,
    required this.visibleWhen,
  });

  final String path;
  final String label;
  final String kind;
  final String hint;
  final num? min;
  final num? max;
  final num? step;
  final List<SettingsOptionSpec> options;
  final String unit;
  final bool isInteger;
  final num? inputMin;
  final num? inputMax;
  final String interfaceKind;
  final String readPath;
  final String requestPath;
  final Map<String, dynamic>? visibleWhen;

  bool get numeric => const <String>{
        'num',
        'selectnum',
        'slider',
        'sliderInput',
      }.contains(kind);

  factory SettingsFieldSpec.fromJson(Map<String, dynamic> json) {
    final interfaceValue = json['interface'];
    final interface = interfaceValue is Map
        ? Map<String, dynamic>.from(interfaceValue)
        : <String, dynamic>{};
    final options = json['options'];
    return SettingsFieldSpec(
      path: _text(json['path']),
      label: _text(json['label']),
      kind: _text(json['kind'], fallback: 'text'),
      hint: _text(json['hint']),
      min: _num(json['min']),
      max: _num(json['max']),
      step: _num(json['step']),
      options: options is List
          ? options
              .whereType<Map<dynamic, dynamic>>()
              .map(
                (item) => SettingsOptionSpec(
                  value: _text(item['value']),
                  label: _text(item['label'], fallback: _text(item['value'])),
                ),
              )
              .toList(growable: false)
          : const <SettingsOptionSpec>[],
      unit: _text(json['unit']),
      isInteger: json['isInteger'] == true,
      inputMin: _num(json['inputMin']),
      inputMax: _num(json['inputMax']),
      interfaceKind: _text(
        interface['kind'],
        fallback: 'config-patch',
      ),
      readPath: _text(interface['readPath'], fallback: _text(json['path'])),
      requestPath: _text(
        interface['requestPath'],
        fallback: _text(json['path']),
      ),
      visibleWhen: json['visibleWhen'] is Map
          ? Map<String, dynamic>.from(json['visibleWhen'] as Map)
          : null,
    );
  }
}

String _text(Object? value, {String fallback = ''}) =>
    value is String ? value : fallback;

num? _num(Object? value) => value is num ? value : null;
