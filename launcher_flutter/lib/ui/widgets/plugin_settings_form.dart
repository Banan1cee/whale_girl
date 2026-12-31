import 'dart:convert';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'launcher_widgets.dart';
import '../../app/launcher_theme.dart';
import '../../data/plugins/plugin_settings_validation.dart';
import '../../data/plugins/plugin_setting_formats.dart';
import '../../data/plugins/plugin_slider_spec.dart';

/// Edits only touched properties; optional absent fields stay absent.
class PluginSettingsForm extends StatefulWidget {
  const PluginSettingsForm(
      {super.key,
      required this.schema,
      required this.value,
      required this.onChanged,
      this.enabled = true});
  final Map<String, dynamic> schema;
  final Map<String, dynamic> value;
  final ValueChanged<Map<String, dynamic>> onChanged;
  final bool enabled;
  @override
  State<PluginSettingsForm> createState() => _PluginSettingsFormState();
}

class _PluginSettingsFormState extends State<PluginSettingsForm> {
  final _controllers = <String, TextEditingController>{};
  final _resetVersions = <String, int>{};
  late final Map<String, dynamic> _draft =
      jsonDecode(jsonEncode(widget.value)) as Map<String, dynamic>;
  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void _update(Map<String, dynamic> parent, String key, Object? value) {
    parent[key] = value;
    widget.onChanged(jsonDecode(jsonEncode(_draft)) as Map<String, dynamic>);
    setState(() {});
  }

  List<Widget> _fields(
      Map<String, dynamic> schema, Map<String, dynamic> parent, String path) {
    final properties = schema['properties'];
    if (properties is! Map) return [const Small('没有声明可编辑字段。')];
    return properties.entries.map<Widget>((entry) {
      final name = '${entry.key}';
      final spec = Map<String, dynamic>.from(entry.value as Map);
      final fieldPath = '$path/$name';
      final value = parent[name];
      final label = '${spec['title'] ?? name}';
      final description = '${spec['description'] ?? ''}';
      final type = spec['type'];
      Widget input;
      if (type == 'object') {
        // Keep the same child state after the first edit attaches an optional
        // object. Replacing it with a Column would dispose its focused input.
        input = PluginSettingsForm(
            key: ValueKey((fieldPath, _resetVersions[fieldPath] ?? 0)),
            schema: spec,
            value: value is Map<String, dynamic> ? value : <String, dynamic>{},
            enabled: widget.enabled,
            onChanged: (v) => _update(parent, name, v));
      } else if (type == 'array' && spec['items'] is Map<String, dynamic>) {
        final itemSchema = spec['items'] as Map<String, dynamic>;
        final items = value is List ? List<dynamic>.from(value) : <dynamic>[];
        void commit() {
          _resetVersions[fieldPath] = (_resetVersions[fieldPath] ?? 0) + 1;
          _update(parent, name, items);
        }

        input =
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (var index = 0; index < items.length; index++) ...[
            PluginSettingsForm(
                key: ValueKey(
                    (fieldPath, index, _resetVersions[fieldPath] ?? 0)),
                schema: {
                  'type': 'object',
                  'required': ['item'],
                  'properties': {
                    'item': {...itemSchema, 'title': '${index + 1}.'}
                  }
                },
                value: {'item': items[index]},
                enabled: widget.enabled,
                onChanged: (v) {
                  items[index] = v['item'];
                  _update(parent, name, items);
                }),
            Wrap(spacing: 6, runSpacing: 6, children: [
              if (index > 0)
                LauncherButton('上移',
                    onPressed: !widget.enabled
                        ? null
                        : () {
                            final previous = items[index - 1];
                            items[index - 1] = items[index];
                            items[index] = previous;
                            commit();
                          }),
              if (index + 1 < items.length)
                LauncherButton('下移',
                    onPressed: !widget.enabled
                        ? null
                        : () {
                            final next = items[index + 1];
                            items[index + 1] = items[index];
                            items[index] = next;
                            commit();
                          }),
              LauncherButton('删除',
                  onPressed: !widget.enabled
                      ? null
                      : () {
                          items.removeAt(index);
                          if (items.isEmpty &&
                              !(schema['required'] is List &&
                                  (schema['required'] as List)
                                      .contains(name))) {
                            parent.remove(name);
                            _resetVersions[fieldPath] =
                                (_resetVersions[fieldPath] ?? 0) + 1;
                            widget.onChanged(jsonDecode(jsonEncode(_draft))
                                as Map<String, dynamic>);
                            setState(() {});
                          } else {
                            commit();
                          }
                        }),
            ]),
            const SizedBox(height: 8),
          ],
          LauncherButton(itemSchema['type'] == 'object' ? '添加一行' : '添加一项',
              onPressed: !widget.enabled ||
                      (spec['maxItems'] is num &&
                          items.length >= (spec['maxItems'] as num))
                  ? null
                  : () {
                      final choices = itemSchema['enum'];
                      items.add(choices is List && choices.isNotEmpty
                          ? choices.first
                          : switch (itemSchema['type']) {
                              'object' => <String, dynamic>{},
                              'boolean' => false,
                              'integer' || 'number' => 0,
                              _ => '',
                            });
                      commit();
                    }),
        ]);
      } else if (type == 'boolean' && spec['enum'] is! List) {
        input = LauncherCheckbox(
            value: value == true,
            label: label,
            enabled: widget.enabled,
            onChanged: (v) => _update(parent, name, v));
      } else if (spec['enum'] is List) {
        final choices = spec['enum'] as List;
        input = LauncherCombo(
            value: value == null ? '' : jsonEncode(value),
            items: choices.map(jsonEncode).toList(),
            enabled: widget.enabled,
            autoSave: false,
            onChanged: (v) {
              if (v != null) _update(parent, name, jsonDecode(v));
            });
      } else if (spec['format'] == 'notice') {
        input = Small(
            value is String ? value : '${spec['default'] ?? description}');
      } else {
        final controller = _controllers.putIfAbsent(
            fieldPath,
            () => TextEditingController(
                text: value == null
                    ? ''
                    : type == 'array'
                        ? jsonEncode(value)
                        : '$value'));
        final maxLines =
            type == 'array' || {'multiline', 'ranges'}.contains(spec['format'])
                ? 4
                : 1;
        final field = TextField(
            controller: controller,
            enabled: widget.enabled,
            obscureText: spec['format'] == 'secret',
            maxLines: maxLines,
            decoration: InputDecoration(
                hintText: parent.containsKey(name) ? null : '未设置（修改后才写入）'),
            onChanged: (text) {
              Object? parsed = text;
              if (type == 'string') {
                try {
                  parsed = normalizePluginSettingString(
                      spec['format'] as String? ?? '', text);
                } on FormatException {
                  /* Preserve invalid drafts for save validation. */
                }
              }
              if (type == 'integer' || type == 'number') {
                final number = num.tryParse(text);
                parsed = number != null && number.isFinite ? number : text;
              }
              if (type == 'array') {
                try {
                  parsed = jsonDecode(text);
                } catch (_) {
                  parsed = text;
                }
              }
              _update(parent, name, parsed);
            });
        input = maxLines == 1 ? LauncherInputHeight(child: field) : field;
      }
      final slider =
          spec['enum'] == null ? PluginSliderSpec.fromSchema(spec) : null;
      if (slider != null) {
        input =
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Slider(
              min: slider.minimum,
              max: slider.maximum,
              value: slider.clamp(value is num ? value : slider.minimum),
              onChanged: !widget.enabled
                  ? null
                  : (raw) {
                      final rounded = slider.roundValue(raw);
                      _controllers[fieldPath]?.text = '$rounded';
                      _update(parent, name, rounded);
                    }),
          input,
        ]);
      }
      if (type == 'string' && spec['format'] == 'color') {
        input =
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          input,
          Align(
              alignment: Alignment.centerLeft,
              child: LauncherButton('选择…',
                  onPressed: !widget.enabled
                      ? null
                      : () async {
                          var initial = '#FFFFFF';
                          try {
                            initial = normalizePluginSettingString('color',
                                _controllers[fieldPath]?.text ?? '$value');
                          } on FormatException {
                            /* WPF falls back to white for invalid drafts. */
                          }
                          final selected = await showLauncherDialog<String>(
                              variant: 'pluginChoice',
                              title: '调色',
                              context: context,
                              barrierDismissible: false,
                              builder: (_) =>
                                  _PluginColorDialog(initial: initial));
                          if (!mounted || selected == null) return;
                          _controllers[fieldPath]?.text = selected;
                          _update(parent, name, selected);
                        })),
        ]);
      }
      if (type == 'string' && {'file', 'directory'}.contains(spec['format'])) {
        final textInput = input;
        input =
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          textInput,
          const SizedBox(height: 6),
          Align(
              alignment: Alignment.centerLeft,
              child: LauncherButton('浏览…',
                  onPressed: !widget.enabled
                      ? null
                      : () async {
                          try {
                            final selected = spec['format'] == 'directory'
                                ? await getDirectoryPath()
                                : (await openFile())?.path;
                            if (!mounted || selected == null) return;
                            _controllers[fieldPath]?.text = selected;
                            _update(parent, name, selected);
                          } catch (error) {
                            if (!mounted) return;
                            await showAppDialog(context,
                                title: '无法选择路径', body: '$error');
                          }
                        })),
        ]);
      }
      String? error;
      if (type != 'object' && parent.containsKey(name)) {
        try {
          validatePluginSettings(spec, value, label);
        } on FormatException catch (failure) {
          error = failure.message;
        }
      }
      final required = schema['required'];
      if (!(required is List && required.contains(name)) &&
          spec['format'] != 'notice') {
        input =
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          input,
          Align(
              alignment: Alignment.centerLeft,
              child: LauncherButton('清除（未设置）',
                  key: ValueKey('unset:$fieldPath'),
                  onPressed: !widget.enabled
                      ? null
                      : () {
                          parent.remove(name);
                          _resetVersions[fieldPath] =
                              (_resetVersions[fieldPath] ?? 0) + 1;
                          _controllers[fieldPath]?.clear();
                          widget.onChanged(jsonDecode(jsonEncode(_draft))
                              as Map<String, dynamic>);
                          setState(() {});
                        })),
        ]);
      }
      return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: FieldRow(
              label: label,
              note: description,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  input,
                  if (error != null)
                    Small(error, color: LauncherTheme.of(context).colors.bad),
                ],
              )));
    }).toList();
  }

  @override
  Widget build(BuildContext context) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: _fields(widget.schema, _draft, ''));
}

/// Same RGB channels and confirm/cancel contract as WPF ColorPickerWindow.
class _PluginColorDialog extends StatefulWidget {
  const _PluginColorDialog({required this.initial});
  final String initial;
  @override
  State<_PluginColorDialog> createState() => _PluginColorDialogState();
}

class _PluginColorDialogState extends State<_PluginColorDialog> {
  late final List<double> channels = [
    for (var i = 1; i < 7; i += 2)
      int.parse(widget.initial.substring(i, i + 2), radix: 16).toDouble()
  ];
  String get hex =>
      '#${channels.map((v) => v.round().toRadixString(16).padLeft(2, '0')).join().toUpperCase()}';
  @override
  Widget build(BuildContext context) => LauncherDialog(
      width: 430,
      title: const H2('调色'),
      actions: [
        LauncherButton('取消', onPressed: () => Navigator.pop(context)),
        LauncherButton('确定',
            kind: LauncherButtonKind.primary,
            onPressed: () => Navigator.pop(context, hex)),
      ],
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
            height: 54,
            decoration: BoxDecoration(
                color:
                    Color(0xff000000 | int.parse(hex.substring(1), radix: 16)),
                borderRadius: BorderRadius.circular(10))),
        const SizedBox(height: 6),
        Small(hex),
        const SizedBox(height: 12),
        for (var i = 0; i < 3; i++)
          Row(children: [
            SizedBox(width: 26, child: Text(['R', 'G', 'B'][i])),
            Expanded(
                child: Slider(
                    key: ValueKey('color-channel-$i'),
                    min: 0,
                    max: 255,
                    value: channels[i],
                    onChanged: (v) => setState(() => channels[i] = v))),
            SizedBox(
                width: 46,
                child:
                    Text('${channels[i].round()}', textAlign: TextAlign.right)),
          ]),
      ]));
}
