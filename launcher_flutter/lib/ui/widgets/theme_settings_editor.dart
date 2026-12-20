import 'package:material_ui/material_ui.dart';

import '../../app/launcher_controller.dart';
import '../../data/theme/theme_declared_settings.dart';
import '../../data/theme/launcher_theme_package.dart';

class ThemeSettingsEditor extends StatefulWidget {
  const ThemeSettingsEditor({
    super.key,
    required this.controller,
    required this.theme,
  });

  final LauncherAppController controller;
  final LauncherThemePackage theme;

  @override
  State<ThemeSettingsEditor> createState() => _ThemeSettingsEditorState();
}

class _ThemeSettingsEditorState extends State<ThemeSettingsEditor> {
  Map<String, Object?> _values = <String, Object?>{};
  bool _loading = true;
  bool _saving = false;
  String? _error;

  List<Map<String, dynamic>> get _definitions {
    final raw = widget.theme.metadata['settings'];
    return raw is List
        ? raw.whereType<Map<String, dynamic>>().toList(growable: false)
        : const <Map<String, dynamic>>[];
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final model = ThemeDeclaredSettings(
        definitions: _definitions,
        storage: widget.controller.storageForTheme(widget.theme.id),
      );
      final values = await model.load();
      if (mounted) {
        setState(() {
          _values = Map<String, Object?>.from(values);
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = '读取主题设置失败：$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final model = ThemeDeclaredSettings(
        definitions: _definitions,
        storage: widget.controller.storageForTheme(widget.theme.id),
      );
      final previous = await model.load();
      final changed = await model.save(_values);
      if (changed) {
        final changedKeys = <String>[
          for (final setting in _definitions)
            if (previous[setting['key']] != _values[setting['key']])
              setting['key'] as String,
        ];
        if (changedKeys.isNotEmpty) {
          widget.controller.announceThemeStorageChange(widget.theme.id,
              operation: 'set', keys: changedKeys);
        }
      }
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('主题设置已保存。')));
      }
    } catch (error) {
      if (mounted) setState(() => _error = '保存主题设置失败：$error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_definitions.isEmpty) return const SizedBox.shrink();
    return Card(
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('主题设置', style: TextStyle(fontWeight: FontWeight.w700)),
            if (_loading)
              const LinearProgressIndicator()
            else ...[
              for (final setting in _definitions)
                if (setting['type'] == 'boolean')
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(setting['label'] as String),
                    value: _values[setting['key']] as bool? ??
                        setting['default'] as bool,
                    onChanged: (value) => setState(
                        () => _values[setting['key'] as String] = value),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${setting['label']} · '
                            '${(_values[setting['key']] as num? ?? setting['default'] as num).toStringAsFixed(2)}'),
                        Slider(
                          min: (setting['min'] as num).toDouble(),
                          max: (setting['max'] as num).toDouble(),
                          value: (_values[setting['key']] as num? ??
                                  setting['default'] as num)
                              .toDouble(),
                          onChanged: (value) => setState(
                              () => _values[setting['key'] as String] = value),
                        ),
                      ],
                    ),
                  ),
              if (_error != null)
                Text(_error!, style: const TextStyle(color: Colors.red)),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.tonal(
                  onPressed: _loading || _saving ? null : _save,
                  child: Text(_saving ? '正在保存…' : '保存主题设置'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
