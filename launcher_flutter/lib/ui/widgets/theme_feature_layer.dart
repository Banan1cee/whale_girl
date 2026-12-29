import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/launcher_controller.dart';
import '../../app/launcher_theme.dart';
import '../../data/theme/theme_features.dart';
import '../tokens/launcher_tokens.dart';
import 'launcher_widgets.dart';

/// Renders trusted controls *above* the WebView texture. HTML supplies the slot
/// and may change it, but cannot cover inputs, inspect their values or
/// synthesize a click on them. The rest of the texture stays interactive.
class ThemeFeatureLayer extends StatefulWidget {
  const ThemeFeatureLayer(
      {super.key, required this.panel, required this.onSearch});
  final VoidCallback onSearch;
  final Widget Function(LauncherPage page) panel;

  @override
  State<ThemeFeatureLayer> createState() => ThemeFeatureLayerState();
}

class ThemeFeatureLayerState extends State<ThemeFeatureLayer> {
  ThemeFeatureViewport? _view;
  ThemeFeatureViewport? _lastVisible;
  final _visited = <LauncherPage, ThemeFeature>{};
  final _bindings = <LauncherPage, ThemeFeatureBindings>{};
  bool _switching = false;

  // The same editor can outlive a quick action, including while offstage.
  // Reload only the page which received a confirmed change. Its draft store
  // preserves any newer edits made while the request was in flight.
  Future<void> afterWrite(LauncherPage page) async {
    if (!mounted) return;
    final refresh = _bindings[page]?.refresh?.run;
    if (refresh != null) await refresh();
  }

  bool _invoking = false;

  Future<String?> present(
      ThemeFeatureViewport? next, bool Function() active) async {
    if (!mounted || !active()) return 'THEME_INACTIVE';
    if (_switching || _invoking) return 'FEATURE_BUSY';
    _switching = true;
    try {
      final changed = next?.feature != _view?.feature;
      if (_view != null && changed) {
        FocusManager.instance.primaryFocus?.unfocus();
        if (!await AutoSaveForm.flushAll(
            timeout: const Duration(seconds: 15))) {
          return 'SAVE_PENDING';
        }
      }
      if (!mounted || !active()) return 'THEME_INACTIVE';
      setState(() {
        _view = next;
        // Collapsing a dialog must not change the responsive form branch
        // and recreate its editable fields while they are offstage.
        if (next?.visible == true) _lastVisible = next;
        if (next != null) {
          final page = LauncherPage.values.byName(next.feature.page);
          if (_visited[page] != next.feature) {
            _visited[page] = next.feature;
            _bindings[page] = ThemeFeatureBindings();
          }
        }
      });
      // An immediate invoke() must see the new group's enabled callbacks.
      if (changed) await WidgetsBinding.instance.endOfFrame;
      return mounted && active() ? null : 'THEME_INACTIVE';
    } finally {
      _switching = false;
    }
  }

  bool _isVisible(ThemeFeature feature) {
    final view = _view;
    if (!mounted || view == null || view.feature != feature || !view.visible) {
      return false;
    }
    final box = context.findRenderObject();
    return box is RenderBox &&
        box.attached &&
        box.hasSize &&
        box.size.width * view.width >= 360 &&
        box.size.height * view.height >= 128;
  }

  List<Map<String, Object?>>? actions(ThemeFeature feature) {
    if (!_isVisible(feature)) {
      return null;
    }
    final commands =
        _bindings[LauncherPage.values.byName(feature.page)]?.commands;
    return [
      for (final key in feature.actions)
        if (commands?[key] != null)
          {
            'action': key,
            'label': commands![key]!.label,
            'enabled': !_invoking && !_switching && commands[key]!.run != null,
          },
    ];
  }

  Future<String?> invoke(
      ThemeFeature feature, String action, bool Function() active) async {
    if (!mounted || !active()) return 'THEME_INACTIVE';
    if (_invoking || _switching) return 'FEATURE_BUSY';
    final page = LauncherPage.values.byName(feature.page);
    ThemeFeatureAction? current() =>
        _isVisible(feature) ? _bindings[page]?.commands[action] : null;
    final command = current();
    if (command?.run == null) return 'FEATURE_UNAVAILABLE';
    _invoking = true;
    try {
      final allowed = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text('主题请求${command!.label}'),
          content: Text('将在“${feature.label}”中执行“${command.label}”。'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: const Text('取消')),
            FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: const Text('继续')),
          ],
        ),
      );
      if (!mounted || !active()) return 'THEME_INACTIVE';
      if (allowed != true) return 'USER_CANCELLED';
      final confirmed = current();
      final run = confirmed?.run;
      if (run == null || command?.label != confirmed?.label) {
        return 'FEATURE_UNAVAILABLE';
      }
      await run();
      return null;
    } finally {
      _invoking = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final view = _view;
    if (_visited.isEmpty) return const SizedBox.shrink();
    final visible = view?.visible == true;
    final parent = LauncherTheme.of(context);
    final dark = view?.dark ?? Theme.of(context).brightness == Brightness.dark;
    final base = dark ? LauncherColors.dark() : LauncherColors.light();
    final accent =
        view?.accent == null ? parent.colors.accent : Color(view!.accent!);
    final colors = base.copyWith(
      accent: accent,
      accentDim: accent.withValues(alpha: .09),
      accentSoft: accent.withValues(alpha: .16),
      primaryBg: accent,
      primaryFg: accent.computeLuminance() > .18 ? Colors.black : Colors.white,
      primaryHover: Colors.white.withValues(alpha: .16),
      ghostBg: base.cardBg.withValues(alpha: dark ? .64 : .8),
      fieldBg: base.fieldBg.withValues(alpha: .85),
    );
    final theme = buildLauncherTheme(colors, tokens: parent.tokens);
    return LayoutBuilder(builder: (context, constraints) {
      final size = constraints.biggest;
      final width = size.width * (_lastVisible?.width ?? 1);
      final height = size.height * (_lastVisible?.height ?? 1);
      final fits = width >= 360 && height >= 128;
      return Stack(children: [
        Positioned(
          left: visible ? view!.x * size.width : 0,
          top: visible ? view!.y * size.height : 0,
          width: fits ? width : size.width,
          height: fits ? height : size.height,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(view?.flat == true ? 18 : 0),
            child: LauncherTheme(
              colors: colors,
              config: parent.config,
              tokens: parent.tokens,
              child: Theme(
                data: theme,
                child: MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                      disableAnimations: view?.still == true ||
                          MediaQuery.disableAnimationsOf(context)),
                  child: Stack(fit: StackFit.expand, children: [
                    for (final item in _visited.entries)
                      _panel(item.key, item.value,
                          fits && visible && item.value == view!.feature),
                  ]),
                ),
              ),
            ),
          ),
        ),
        if (!fits && visible)
          Positioned(
              left: view!.x * size.width,
              top: view.y * size.height,
              width: width,
              height: height,
              child: const Center(
                  child: Text('请放大功能区（至少 360 × 128）',
                      overflow: TextOverflow.ellipsis))),
      ]);
    });
  }

  Widget _panel(LauncherPage page, ThemeFeature feature, bool show) {
    return Offstage(
      key: ValueKey(page),
      offstage: !show,
      child: ExcludeFocus(
        excluding: !show,
        child: TickerMode(
          enabled: show,
          child: ThemeFeatureScope(
            feature: feature,
            bindings: _bindings[page]!,
            flat: _view?.feature == feature && _view!.flat,
            headerActions:
                _view?.feature == feature ? _view!.headerActions : const {},
            field: _view?.feature == feature ? _view?.field : null,
            child: CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.keyK, control: true):
                    widget.onSearch,
              },
              child: Material(
                  type: MaterialType.transparency, child: widget.panel(page)),
            ),
          ),
        ),
      ),
    );
  }
}
