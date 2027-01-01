import 'dart:async';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:material_ui/material_ui.dart';
import '../../data/theme/theme_features.dart';

/// These callbacks are supplied by the same state objects as the visible
/// controls. Never pass values from a WebView into a privileged control.
class ThemeFeatureAction {
  const ThemeFeatureAction(this.label, this.run) : choices = null;
  const ThemeFeatureAction.choose(this.label, this.choices) : run = null;
  final String label;
  final FutureOr<void> Function()? run;
  final Iterable<ThemeActionChoice> Function()? choices;

  bool get enabled => run != null || choices?.call().isNotEmpty == true;
}

/// A target never crosses the theme bridge. Rebuild this list on confirmation
/// so that a changed account, selection or installed version invalidates it.
class ThemeActionChoice {
  const ThemeActionChoice(this.key, this.label, this.run,
      {this.thumbnail, this.publicId});
  // 仅限其他目录已授权公开的编号。版本、哈希和联系人仍由宿主独立核对。
  final String? publicId;
  final Object key;
  final String label;
  final FutureOr<void> Function() run;
  final WidgetBuilder? thumbnail;

  static ThemeActionChoice? byPublicId(
          Iterable<ThemeActionChoice> choices, String id) =>
      choices.where((item) => item.publicId == id).singleOrNull;

  ThemeActionChoice? recheck(
          Iterable<ThemeActionChoice> choices, String? target) =>
      choices
          .where((item) =>
              item.key == key &&
              item.label == label &&
              (target == null || item.publicId == target))
          .singleOrNull;
}

class ThemeFeatureBindings {
  bool loading = false;
  Map<String, Object> summary = const {};
  List<Map<String, Object>> items = const [];
  ThemeFeatureAction? refresh;
  Map<String, ThemeFeatureAction> commands = const {};
}

class ThemeFeatureScope extends InheritedWidget {
  const ThemeFeatureScope({
    super.key,
    required this.feature,
    this.field,
    this.flat = false,
    this.document = false,
    this.headerActions = const {},
    required this.bindings,
    required super.child,
  });

  final ThemeFeature feature;
  final String? field;
  final bool flat, document;
  final Set<String> headerActions;
  final ThemeFeatureBindings bindings;
  String get section => feature.section;
  static ThemeFeatureScope? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ThemeFeatureScope>();

  // 投影仅包含显式列出的状态和目录摘要。不能使用原始配置和操作目标。
  void project(
      {bool loading = false,
      Map<String, Object> summary = const {},
      Iterable<Map<String, Object>> items = const []}) {
    if (!document) return;
    bindings.loading = loading;
    bindings.summary = summary;
    bindings.items = items.take(300).toList(growable: false);
  }

  void bind(Map<String, ThemeFeatureAction> actions) {
    bindings.refresh = actions['refresh'];
    bindings.commands = {
      for (final key in feature.actions)
        if (actions.containsKey(key)) key: actions[key]!,
    };
  }

  // A nested editor owns its own state and can contribute handlers without
  // passing form values through either its parent or JavaScript.
  void addCommands(Map<String, ThemeFeatureAction> actions) {
    for (final key in feature.actions) {
      if (actions.containsKey(key)) bindings.commands[key] = actions[key]!;
    }
  }

  @override
  bool updateShouldNotify(ThemeFeatureScope oldWidget) =>
      oldWidget.feature != feature ||
      oldWidget.bindings != bindings ||
      oldWidget.field != field ||
      oldWidget.document != document ||
      oldWidget.flat != flat ||
      !setEquals(oldWidget.headerActions, headerActions);
}

/// Search can point directly at a trusted editor. It never puts a caret in a
/// password field or forwards a field value to JavaScript.
Widget settingTarget(BuildContext context, String path, Widget child,
    {String? alias}) {
  final selected = ThemeFeatureScope.of(context)?.field;
  if (selected == null || (selected != path && selected != alias)) return child;
  return _FieldHighlight(key: ValueKey(selected), child: child);
}

class _FieldHighlight extends StatefulWidget {
  const _FieldHighlight({super.key, required this.child});
  final Widget child;
  @override
  State<_FieldHighlight> createState() => _FieldHighlightState();
}

class _FieldHighlightState extends State<_FieldHighlight> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Scrollable.ensureVisible(context,
          alignment: .28,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic);
    });
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    return DecoratedBox(
        decoration: BoxDecoration(
            color: color.withValues(alpha: .09),
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: color.withValues(alpha: .64))),
        child: Padding(padding: const EdgeInsets.all(8), child: widget.child));
  }
}
