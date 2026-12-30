import 'package:flutter/foundation.dart' show setEquals;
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

class ThemeFeatureLayerState extends State<ThemeFeatureLayer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _entrance;
  late final Animation<Offset> _slide;
  bool _reduceMotion = false;
  final _snapshot = SnapshotController();
  Rect? _from;
  Rect _box(ThemeFeatureViewport v) =>
      Rect.fromLTWH(v.x, v.y, v.width, v.height);

  @override
  void initState() {
    super.initState();
    _entrance = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 205), value: 1);
    _slide = _entrance
        .drive(CurveTween(curve: const Cubic(.2, .75, .28, 1)))
        .drive(Tween(begin: const Offset(0, .012), end: Offset.zero));
  }

  @override
  void dispose() {
    _snapshot.dispose();
    _entrance.dispose();
    super.dispose();
  }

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
      final old = _view;
      if (next?.document == true && old != null && !old.document) {
        return 'FEATURE_BUSY';
      }
      if (next?.document == true &&
          old?.document == true &&
          next?.feature == old?.feature) {
        return null;
      }
      final changed =
          next?.feature != old?.feature || next?.document != old?.document;
      final reveal = old?.staged == true && next?.staged == false;
      final moved = old != null &&
          next != null &&
          old.visible &&
          next.visible &&
          _box(old) != _box(next);
      if (next?.frozen == true &&
          (changed || old?.visible != true || old?.staged == true)) {
        return 'FEATURE_INACTIVE';
      }
      if (old != null && !old.document && changed) {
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
          if (_visited[page] != next.feature ||
              old?.document != next.document) {
            _rendered = null;
            _visited[page] = next.feature;
            _bindings[page] = ThemeFeatureBindings();
          }
        }
      });
      // 主题只提交一次轨迹。逐帧更新合成变换，不重建或重新测量业务表单。
      _snapshot.allowSnapshotting =
          next?.frozen == true && next?.visible == true;
      final plan = next?.motion;
      final reflow = !changed && !reveal && moved && plan?.reflow != null;
      if (next == null ||
          !next.visible ||
          next.staged ||
          next.frozen ||
          (!next.flat && plan == null) ||
          next.still ||
          _reduceMotion ||
          plan?.duration == 0) {
        _from = null;
        _entrance.value = 1;
      } else if (changed || reveal || reflow) {
        _from = reflow
            ? Rect.lerp(
                _from ?? _box(old),
                _box(old),
                old.motion?.reflow == null
                    ? 1
                    : old.motion!.sample(_entrance.value, 4))
            : null;
        _entrance.duration = Duration(milliseconds: plan?.duration ?? 205);
        _entrance.forward(from: 0);
      }
      // An immediate invoke() must see the new group's enabled callbacks.
      if (changed ||
          reveal ||
          next?.staged == true ||
          old?.frozen != next?.frozen) {
        await WidgetsBinding.instance.endOfFrame;
      }
      return mounted && active() ? null : 'THEME_INACTIVE';
    } finally {
      _switching = false;
    }
  }

  bool _inDocument(ThemeFeature feature) =>
      mounted && _view?.document == true && _view?.feature == feature;

  Map<String, Object?>? describe(ThemeFeature feature, bool canRead) {
    if (!_inDocument(feature) || _switching) return null;
    final data = _bindings[LauncherPage.values.byName(feature.page)]!;
    return {
      'id': feature.id,
      'loading': data.loading,
      'summary': canRead ? data.summary : const <String, Object>{},
      'items': canRead ? data.items : const <Map<String, Object>>[],
      'actions': [
        for (final key in feature.actions)
          if (data.commands[key] case final command?)
            {
              'action': key,
              'label': command.label,
              'enabled': !_invoking && command.enabled,
              'editor': !feature.canRequest(key)
            },
      ],
    };
  }

  bool _isVisible(ThemeFeature feature) {
    final view = _view;
    if (!mounted ||
        view == null ||
        view.feature != feature ||
        !view.visible ||
        view.staged ||
        view.frozen) {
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
            'enabled': !_invoking && !_switching && commands[key]!.enabled,
          },
    ];
  }

  Future<String?> invoke(
      ThemeFeature feature, String action, bool Function() active,
      {bool document = false, String? target}) async {
    if (!mounted || !active()) return 'THEME_INACTIVE';
    if (_invoking || _switching) return 'FEATURE_BUSY';
    final page = LauncherPage.values.byName(feature.page);
    ThemeFeatureAction? current() => (document
            ? _inDocument(feature) && feature.canRequest(action)
            : _isVisible(feature))
        ? _bindings[page]?.commands[action]
        : null;
    final command = current();
    if (command == null || !command.enabled) return 'FEATURE_UNAVAILABLE';
    _invoking = true;
    try {
      final choices = command.choices;
      if (target != null && (!document || choices == null)) {
        return 'FEATURE_UNAVAILABLE';
      }
      if (choices != null) {
        final matches = target == null
            ? null
            : choices().where((item) => item.publicId == target).singleOrNull;
        if (target != null && matches == null) return 'FEATURE_UNAVAILABLE';
        final selected = await showDialog<ThemeActionChoice>(
          context: context,
          builder: (dialog) => matches == null
              ? _TargetPicker(
                  title: command.label,
                  choices: choices().toList(growable: false))
              : AlertDialog(
                  title: Text('主题请求${command.label}'),
                  content: Column(mainAxisSize: MainAxisSize.min, children: [
                    if (matches.thumbnail != null)
                      SizedBox(
                          width: 112,
                          height: 112,
                          child: matches.thumbnail!(dialog)),
                    Text(matches.label)
                  ]),
                  actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(dialog),
                          child: const Text('取消')),
                      FilledButton(
                          onPressed: () => Navigator.pop(dialog, matches),
                          child: const Text('继续')),
                    ]),
        );
        if (!mounted || !active()) return 'THEME_INACTIVE';
        if (selected == null) return 'USER_CANCELLED';
        final confirmed = current();
        if (confirmed?.label != command.label || confirmed?.choices == null) {
          return 'FEATURE_UNAVAILABLE';
        }
        final fresh = confirmed!.choices!().where((item) =>
            item.key == selected.key &&
            item.label == selected.label &&
            (target == null || item.publicId == target));
        final chosen = fresh.singleOrNull;
        if (chosen == null) return 'FEATURE_UNAVAILABLE';
        await chosen.run();
        return null;
      }
      final allowed = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text('主题请求${command.label}'),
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
      if (run == null || command.label != confirmed?.label) {
        return 'FEATURE_UNAVAILABLE';
      }
      await run();
      return null;
    } finally {
      _invoking = false;
    }
  }

  // Offstage 继续保留表单与滚动状态。各页持有自己的主题上下文，
  // 这样当前页的位置或配色改变时，不会让所有已访问页面一起重建。
  final _editors = <LauncherPage, Widget>{};
  ThemeFeatureViewport? _rendered;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (_reduceMotion && !_entrance.isCompleted) _entrance.value = 1;
    _rendered = null;
  }

  @override
  void didUpdateWidget(covariant ThemeFeatureLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 宿主的控制器和业务状态可能已变，显示时使用最新的 panel 回调。
    _rendered = null;
  }

  bool _sameEditor(ThemeFeatureViewport view) {
    final old = _rendered;
    return old != null &&
        old.feature == view.feature &&
        old.document == view.document &&
        old.flat == view.flat &&
        old.field == view.field &&
        old.dark == view.dark &&
        old.accent == view.accent &&
        old.still == view.still &&
        setEquals(old.headerActions, view.headerActions);
  }

  Widget _editor(
      BuildContext context, LauncherPage page, ThemeFeatureViewport view) {
    final parent = LauncherTheme.of(context);
    final dark = view.dark;
    final base = dark ? LauncherColors.dark() : LauncherColors.light();
    final accent =
        view.accent == null ? parent.colors.accent : Color(view.accent!);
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
    return LauncherTheme(
      colors: colors,
      config: parent.config,
      tokens: parent.tokens,
      child: Theme(
        data: theme,
        child: MediaQuery(
          data: MediaQuery.of(context).copyWith(
              disableAnimations:
                  view.still || MediaQuery.disableAnimationsOf(context)),
          child: ThemeFeatureScope(
            feature: view.feature,
            bindings: _bindings[page]!,
            document: view.document,
            flat: view.flat,
            headerActions: view.headerActions,
            field: view.field,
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

  @override
  Widget build(BuildContext context) {
    final view = _view;
    if (view != null && (view.visible || view.document)) {
      if (!_sameEditor(view)) {
        final page = LauncherPage.values.byName(view.feature.page);
        _editors[page] = _editor(context, page, view);
        _rendered = view;
      }
    } else {
      _rendered = null;
    }
    if (_editors.isEmpty) return const SizedBox.shrink();
    final visible = view?.visible == true;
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
          child: AnimatedBuilder(
            animation: _entrance,
            child: RepaintBoundary(
                child: ClipRRect(
              borderRadius: BorderRadius.circular(view?.flat == true ? 18 : 0),
              child: SnapshotWidget(
                  controller: _snapshot,
                  mode: SnapshotMode.permissive,
                  child: RepaintBoundary(
                    child: Stack(fit: StackFit.expand, children: [
                      for (final entry in _editors.entries)
                        _panel(
                            entry.key,
                            entry.value,
                            fits &&
                                visible &&
                                entry.key.name == view!.feature.page),
                    ]),
                  )),
            )),
            builder: (context, child) {
              final t = _entrance.value;
              final plan = _from == null ? view?.motion : null;
              final moving = t < 1;
              final hidden = view?.staged == true;
              final block = hidden ||
                  view?.frozen == true ||
                  (moving && (plan?.sample(t, 3) ?? 1) < .65);
              final alpha = hidden ? 0.0 : plan?.sample(t, 3) ?? 1.0;
              final scale = plan?.sample(t, 2) ?? 1.0;
              final offset = _from != null
                  ? Offset.zero
                  : plan == null
                      ? _slide.value
                      : Offset(plan.sample(t, 0), plan.sample(t, 1));
              final end = Offset(
                  (view?.x ?? 0) * size.width, (view?.y ?? 0) * size.height);
              final start = _from;
              final progress = view?.motion?.reflow == null
                  ? 1.0
                  : view!.motion!.sample(t, 4);
              final shift = start == null
                  ? Offset.zero
                  : (Offset(start.left * size.width, start.top * size.height) -
                          end) *
                      (1 - progress);
              return ExcludeSemantics(
                  excluding: block,
                  child: AbsorbPointer(
                      absorbing: block,
                      child: Transform.translate(
                          offset: shift,
                          child: Transform.scale(
                              alignment: Alignment.topLeft,
                              scaleX: start == null || !moving
                                  ? 1
                                  : 1 +
                                      (start.width / view!.width - 1) *
                                          (1 - progress),
                              scaleY: start == null || !moving
                                  ? 1
                                  : 1 +
                                      (start.height / view!.height - 1) *
                                          (1 - progress),
                              child: FractionalTranslation(
                                  translation: offset,
                                  child: Transform.scale(
                                      scale: scale,
                                      child: Opacity(
                                          opacity: alpha, child: child)))))));
            },
          ),
        ),
        if (!fits && visible && !view!.staged)
          Positioned(
              left: view.x * size.width,
              top: view.y * size.height,
              width: width,
              height: height,
              child: const Center(
                  child: Text('请放大功能区（至少 360 × 128）',
                      overflow: TextOverflow.ellipsis))),
      ]);
    });
  }

  Widget _panel(LauncherPage page, Widget editor, bool show) {
    return Offstage(
      key: ValueKey(page),
      offstage: !show,
      child: ExcludeFocus(
        excluding: !show || _view?.staged == true || _view?.frozen == true,
        child:
            TickerMode(enabled: show && _view?.frozen != true, child: editor),
      ),
    );
  }
}

class _TargetPicker extends StatefulWidget {
  const _TargetPicker({required this.title, required this.choices});
  final String title;
  final List<ThemeActionChoice> choices;
  @override
  State<_TargetPicker> createState() => _TargetPickerState();
}

class _TargetPickerState extends State<_TargetPicker> {
  String _query = '';
  ThemeActionChoice? _selected;

  @override
  Widget build(BuildContext context) {
    final options = _query.isEmpty
        ? widget.choices
        : widget.choices
            .where((item) => item.label.toLowerCase().contains(_query))
            .toList(growable: false);
    return AlertDialog(
      title: Text('主题请求${widget.title}'),
      content: SizedBox(
        width: 460,
        height: 346,
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('请选择操作对象。列表和选择仅在启动器中显示。'),
          const SizedBox(height: 10),
          TextField(
            decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search), hintText: '搜索列表'),
            onChanged: (v) => setState(() {
              _query = v.trim().toLowerCase();
              _selected = null;
            }),
          ),
          const SizedBox(height: 8),
          Expanded(
              child: options.isEmpty
                  ? const Center(child: Text('没有匹配的项目'))
                  : ListView.builder(
                      itemCount: options.length,
                      itemBuilder: (context, index) {
                        final item = options[index];
                        final chosen = identical(item, _selected);
                        return ListTile(
                          selected: chosen,
                          selectedTileColor:
                              Theme.of(context).colorScheme.primaryContainer,
                          leading: item.thumbnail == null
                              ? null
                              : SizedBox.square(
                                  dimension: 38,
                                  child: item.thumbnail!(context)),
                          title: Text(item.label,
                              maxLines: 3, overflow: TextOverflow.ellipsis),
                          trailing: Icon(chosen
                              ? Icons.check_circle
                              : Icons.radio_button_unchecked),
                          onTap: () => setState(() => _selected = item),
                        );
                      },
                    )),
        ]),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
            onPressed: _selected == null
                ? null
                : () => Navigator.pop(context, _selected),
            child: const Text('继续')),
      ],
    );
  }
}
