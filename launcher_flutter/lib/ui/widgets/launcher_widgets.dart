import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui show ImageFilter;
import 'package:flutter/services.dart';
import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoSwitch;

import 'package:material_ui/material_ui.dart';

import '../../data/config/launcher_ui_config.dart';
import '../../data/theme/launcher_theme_package.dart'
    show LauncherChromeTokens, LauncherDialogStyle, contrastRatio;
import '../tokens/launcher_tokens.dart';
import '../../app/launcher_theme.dart' show LauncherTheme, buildLauncherTheme;

import 'input_rules.dart';
import 'theme_feature_scope.dart';
export 'input_rules.dart';
export 'theme_feature_scope.dart';

part 'launcher_menu.dart';
part 'launcher_dialog.dart';

/// Saves only user edits; loading values into controllers never marks a form dirty.
class AutoSaveForm extends StatefulWidget {
  const AutoSaveForm(
      {super.key,
      required this.save,
      required this.child,
      this.rules = const {}});
  final InputRules rules;
  final Future<void> Function() save;
  final Widget child;
  static final Set<AutoSaveFormState> _forms = {};
  static Future<bool> flushAll({
    Duration timeout = const Duration(milliseconds: 1500),
    Iterable<AutoSaveFormState>? forms,
  }) {
    // 切页只提交点击时已有的修改。等待其他表单期间的新输入归下一次提交。
    final targets = {for (final form in forms ?? _forms) form: form.revision};
    var expired = false;
    Future<bool> submit() async {
      for (final entry in targets.entries) {
        final form = entry.key;
        if (expired || form.revision != entry.value) return false;
        if (form.hasPendingChanges &&
            !await form.flush(cancelled: () => expired)) {
          return false;
        }
      }
      return targets.keys.every((form) => !form.hasPendingChanges);
    }

    return submit().timeout(timeout, onTimeout: () {
      expired = true;
      return false;
    });
  }

  static void clearSavedSecret(TextEditingController editor, String sent) {
    final focused = FocusManager.instance.primaryFocus?.context;
    final active = focused?.findAncestorWidgetOfExactType<EditableText>();
    // 回包时用户可能已点回密钥框，甚至把文字改回了发送时的值。
    if (sent.isEmpty || editor.text != sent) return;
    if (active?.controller == editor) {
      of(focused!)?._clearOnBlur = editor;
    } else {
      editor.clear();
    }
  }

  static AutoSaveFormState? of(BuildContext context) =>
      context.findAncestorStateOfType<AutoSaveFormState>();
  @override
  State<AutoSaveForm> createState() => AutoSaveFormState();
}

class AutoSaveFormState extends State<AutoSaveForm> {
  @override
  void initState() {
    super.initState();
    AutoSaveForm._forms.add(this);
    FocusManager.instance.addListener(_focusChanged);
  }

  Timer? _timer;
  int _revision = 0;
  int _savedRevision = 0;
  int? _failedRevision;
  Future<void>? _pending;
  Object? error;
  bool _editing = false;
  TextEditingController? _clearOnBlur;
  int get revision => _revision;
  bool get hasPendingChanges => _revision != _savedRevision;

  void _finishSecretEdit() {
    final secret = _clearOnBlur;
    _clearOnBlur = null;
    if (!hasPendingChanges) secret?.clear();
  }

  void _focusChanged() {
    final focused = FocusManager.instance.primaryFocus?.context;
    final active = focused?.findAncestorWidgetOfExactType<EditableText>();
    if (_clearOnBlur != null && _clearOnBlur != active?.controller) {
      _finishSecretEdit();
    }
    final editing = active != null && AutoSaveForm.of(focused!) == this;
    if (editing == _editing) return;
    _editing = editing;
    _schedule();
  }

  void _schedule([Duration delay = const Duration(milliseconds: 120)]) {
    _timer?.cancel();
    if (_editing ||
        _pending != null ||
        !hasPendingChanges ||
        _failedRevision == _revision) {
      return;
    }
    _timer = Timer(delay, flush);
  }

  void changed({bool immediate = false}) {
    _clearOnBlur = null;
    _revision++;
    _schedule(immediate ? Duration.zero : const Duration(milliseconds: 300));
  }

  // 恢复跨页面保留的草稿，只在离开或明确提交时保存，读取本身不能触发写入。
  void restoreDraft() {
    if (!hasPendingChanges) _revision++;
  }

  Future<bool> submit() {
    // 首次手动保存也支持未改动的默认值，已自动保存的版本不重复写。
    if (_revision == 0) _revision++;
    return flush();
  }

  Future<bool> flush({bool Function()? cancelled}) async {
    if (!mounted) return false;
    _timer?.cancel();
    final target = _revision;
    while (_pending != null) {
      await _pending;
      if (!mounted ||
          cancelled?.call() == true ||
          target != _revision ||
          error != null) {
        return false;
      }
    }
    if (!hasPendingChanges) return true;
    _timer?.cancel();
    final complete = Completer<void>();
    _pending = complete.future;
    try {
      checkInputs(widget.rules);
      await widget.save();
      _savedRevision = target;
      _failedRevision = null;
      error = null;
    } catch (failure) {
      _failedRevision = target;
      error = failure;
    } finally {
      _pending = null;
      complete.complete();
      if (mounted) {
        setState(() {});
        _schedule();
      }
    }
    return !hasPendingChanges;
  }

  @override
  void dispose() {
    _timer?.cancel();
    FocusManager.instance.removeListener(_focusChanged);
    _finishSecretEdit();
    // 页面切换会销毁表单；把最后一次编辑同步提交，避免 debounce 尚未触发就丢失。
    if (hasPendingChanges && _failedRevision != _revision) unawaited(flush());
    AutoSaveForm._forms.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Keep the form mounted on validation errors so focus, scroll position
    // and expanded sections survive while the user corrects a field.
    final message =
        error is FormatException ? (error as FormatException).message : error;
    final banner = error == null
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Wrap(spacing: 8, runSpacing: 6, children: [
              Small('尚未保存：$message',
                  color: LauncherTheme.of(context).colors.bad),
              LauncherButton('重试保存', onPressed: () {
                flush();
              }),
            ]),
          );
    return LayoutBuilder(builder: (context, constraints) {
      if (!constraints.hasBoundedHeight) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[widget.child, banner],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Expanded(child: widget.child),
          banner,
        ],
      );
    });
  }
}

class ResponsiveColumns extends StatelessWidget {
  const ResponsiveColumns(
      {super.key,
      required this.children,
      this.breakpoint = 700,
      this.crossAxisAlignment = CrossAxisAlignment.start});
  final List<Widget> children;
  final double breakpoint;
  final CrossAxisAlignment crossAxisAlignment;
  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, constraints) {
        if (constraints.maxWidth >= breakpoint) {
          return Row(
              crossAxisAlignment: crossAxisAlignment, children: children);
        }
        return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final child in children)
                Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: child is Expanded
                        ? child.child
                        : child is SizedBox && child.child != null
                            ? child.child!
                            : child),
            ]);
      });
}

class H1 extends StatelessWidget {
  const H1(this.text, {super.key, this.color, this.maxLines});
  final String text;
  final Color? color;
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    final c = LauncherTheme.of(context).colors;
    return Text(
      text,
      maxLines: maxLines,
      overflow: maxLines == null ? null : TextOverflow.ellipsis,
      style: TextStyle(
        color: color ?? c.text,
        fontSize: LauncherTheme.of(context)
            .tokens
            .font('title', LauncherTokens.h1, 'size'),
        fontWeight: LauncherTheme.of(context).tokens.fontWeight('title', 700),
        height:
            LauncherTheme.of(context).tokens.font('title', 1.15, 'lineHeight'),
        letterSpacing: LauncherTheme.of(context)
            .tokens
            .font('title', -0.3, 'letterSpacing'),
        shadows: _textHalo(context, color ?? c.text),
      ),
    );
  }
}

class H2 extends StatelessWidget {
  const H2(this.text,
      {super.key, this.color, this.maxLines, this.role = 'title'});
  final String text;
  final Color? color;
  final int? maxLines;
  final String role;

  @override
  Widget build(BuildContext context) {
    final c = LauncherTheme.of(context).colors;
    final scope = ThemeFeatureScope.of(context);
    if (scope?.flat == true && scope?.feature.label == text) {
      return const SizedBox.shrink();
    }
    final skin = _DialogSkin.of(context);
    final font = skin.group('title');
    return Text(
      skin.group('labels').string(text, text),
      textAlign: font.has('align') ? font.alignment() : null,
      maxLines: maxLines,
      overflow: maxLines == null ? null : TextOverflow.ellipsis,
      style: font
          .type(TextStyle(
            color: color ?? c.text,
            fontSize: LauncherTheme.of(context)
                .tokens
                .font(role, LauncherTokens.h2, 'size'),
            fontWeight: LauncherTheme.of(context).tokens.fontWeight(role, 600),
            height:
                LauncherTheme.of(context).tokens.font(role, 1.2, 'lineHeight'),
            letterSpacing:
                LauncherTheme.of(context).tokens.font(role, 0, 'letterSpacing'),
            shadows: _textHalo(context, color ?? c.text),
          ))
          .copyWith(color: color),
    );
  }
}

class Label extends StatelessWidget {
  const Label(this.text, {super.key, this.color});
  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = LauncherTheme.of(context).colors;
    final skin = _DialogSkin.of(context);
    final font = skin.group('body');
    return Text(
      skin.group('labels').string(text, text),
      textAlign: font.has('align') ? font.alignment() : null,
      style: font
          .type(TextStyle(
            color: color ?? c.text2,
            fontSize: LauncherTheme.of(context)
                .tokens
                .font('label', LauncherTokens.label, 'size'),
            fontWeight:
                LauncherTheme.of(context).tokens.fontWeight('label', 600),
            height: LauncherTheme.of(context)
                .tokens
                .font('label', 1.2, 'lineHeight'),
            letterSpacing: LauncherTheme.of(context)
                .tokens
                .font('label', 0, 'letterSpacing'),
            shadows: _textHalo(context, color ?? c.text2),
          ))
          .copyWith(color: color),
    );
  }
}

class Small extends StatelessWidget {
  const Small(this.text,
      {super.key, this.color, this.maxLines, this.textAlign});
  final String text;
  final Color? color;
  final int? maxLines;
  final TextAlign? textAlign;

  @override
  Widget build(BuildContext context) {
    final c = LauncherTheme.of(context).colors;
    final skin = _DialogSkin.of(context);
    final font = skin.group('caption');
    return Text(
      text,
      maxLines: maxLines,
      overflow: maxLines == null ? null : TextOverflow.ellipsis,
      textAlign: textAlign ?? (font.has('align') ? font.alignment() : null),
      style: font
          .type(TextStyle(
            color: color ?? c.muted,
            fontSize: LauncherTheme.of(context)
                .tokens
                .font('caption', LauncherTokens.small, 'size'),
            fontWeight:
                LauncherTheme.of(context).tokens.fontWeight('caption', 400),
            height: LauncherTheme.of(context)
                .tokens
                .font('caption', 1.45, 'lineHeight'),
            letterSpacing: LauncherTheme.of(context)
                .tokens
                .font('caption', 0, 'letterSpacing'),
            shadows: _textHalo(context, color ?? c.muted),
          ))
          .copyWith(color: color),
    );
  }
}

class ValueText extends StatelessWidget {
  const ValueText(this.text, {super.key, this.color, this.bold = true});
  final String text;
  final Color? color;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    final c = LauncherTheme.of(context).colors;
    final skin = _DialogSkin.of(context);
    final font = skin.group('body');
    return Text(
      text,
      textAlign: font.has('align') ? font.alignment() : null,
      style: font
          .type(TextStyle(
            color: color ?? c.text,
            fontSize: LauncherTheme.of(context)
                .tokens
                .font('value', LauncherTokens.value, 'size'),
            fontWeight: LauncherTheme.of(context)
                .tokens
                .fontWeight('value', bold ? 600 : 400),
            height: LauncherTheme.of(context)
                .tokens
                .font('value', 1.2, 'lineHeight'),
            letterSpacing: LauncherTheme.of(context)
                .tokens
                .font('value', 0, 'letterSpacing'),
            shadows: _textHalo(context, color ?? c.text),
          ))
          .copyWith(color: color),
    );
  }
}

class LauncherCard extends StatelessWidget {
  const LauncherCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.margin = EdgeInsets.zero,
    this.color,
    this.borderColor,
    this.radius = LauncherTokens.radiusCard,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry margin;
  final Color? color;
  final Color? borderColor;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final c = LauncherTheme.of(context).colors;
    final tokens = LauncherTheme.of(context).tokens;
    final scope = ThemeFeatureScope.of(context);
    if (scope?.flat == true && color == null && borderColor == null) {
      return Container(
          margin: margin,
          padding: _denseDesktopPadding(context, padding, tokens)
                  .resolve(Directionality.of(context)) *
              .72,
          child: child);
    }
    return Container(
      margin: margin,
      padding: _denseDesktopPadding(context, padding, tokens),
      decoration: BoxDecoration(
        color: color ??
            (ThemeFeatureScope.of(context) == null
                ? c.cardBg
                : c.cardBg.withValues(alpha: .38)),
        border: Border.all(
            color: borderColor ??
                (ThemeFeatureScope.of(context) == null
                    ? c.cardBorder
                    : c.text.withValues(alpha: .08))),
        borderRadius: BorderRadius.circular(tokens.radius(radius)),
      ),
      child: child,
    );
  }
}

class LauncherChip extends StatelessWidget {
  const LauncherChip({
    super.key,
    required this.label,
    this.selected = false,
    this.icon,
    this.onTap,
    this.padding = const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
  });

  final String label;
  final bool selected;
  final IconData? icon;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final c = LauncherTheme.of(context).colors;
    final tokens = LauncherTheme.of(context).tokens;
    final fg = selected ? c.text : c.text2;
    return Material(
      color: selected ? c.accentDim : c.chipBg,
      borderRadius: BorderRadius.circular(
        tokens.chipRadius,
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(
          tokens.chipRadius,
        ),
        child: Container(
          constraints: BoxConstraints(minHeight: tokens.chipHeight),
          padding: _scalePadding(padding, tokens),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(
              tokens.chipRadius,
            ),
            border: Border.all(
                color: selected ? c.accent.withValues(alpha: 0.55) : c.line),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (icon != null) ...<Widget>[
                Icon(icon, size: tokens.font('icon', 14, 'size'), color: fg),
                const SizedBox(width: 6),
              ],
              Flexible(
                  child: Text(label,
                      style: TextStyle(
                        color: fg,
                        fontSize:
                            tokens.font('label', LauncherTokens.body, 'size'),
                        fontWeight: tokens.fontWeight('label', 500),
                      ))),
            ],
          ),
        ),
      ),
    );
  }
}

enum LauncherButtonKind { primary, ghost, top }

class LauncherButton extends StatelessWidget {
  const LauncherButton(
    this.label, {
    super.key,
    this.onPressed,
    this.kind = LauncherButtonKind.ghost,
    this.icon,
    this.padding,
    this.minWidth,
    this.backgroundColor,
    this.foregroundColor,
    this.borderRadius,
    this.danger = false,
    this.showLabel = true,
    this.themeAction,
    this.dialogRole,
  });

  final String? themeAction, dialogRole;

  final String label;
  final VoidCallback? onPressed;
  final LauncherButtonKind kind;
  final IconData? icon;
  final EdgeInsetsGeometry? padding;
  final double? minWidth;
  final Color? backgroundColor, foregroundColor;
  final double? borderRadius;
  final bool danger;
  final bool showLabel;

  @override
  Widget build(BuildContext context) {
    final c = LauncherTheme.of(context).colors;
    final tokens = LauncherTheme.of(context).tokens;
    final skin = _DialogSkin.of(context);
    if (!skin.isEmpty) return _SkinnedDialogButton(this, skin);
    final enabled = onPressed != null;
    Color bg;
    Color fg;
    double radius;
    switch (kind) {
      case LauncherButtonKind.primary:
        bg = c.primaryBg;
        fg = c.primaryFg;
        radius = LauncherTokens.radiusButton;
      case LauncherButtonKind.top:
        bg = Colors.transparent;
        fg = c.text2;
        radius = LauncherTokens.radiusTopButton;
      case LauncherButtonKind.ghost:
        bg = c.ghostBg;
        fg = danger ? c.bad : c.text2;
        radius = LauncherTokens.radiusButton;
    }
    final edge = padding ??
        (kind == LauncherButtonKind.top
            ? LauncherTokens.padTopButton
            : kind == LauncherButtonKind.primary
                ? LauncherTokens.padPrimary
                : LauncherTokens.padGhost);
    final scaledEdge = _scalePadding(edge, tokens);
    final chrome = tokens;
    final scaledRadius = borderRadius ??
        (kind == LauncherButtonKind.top
            ? tokens.radius(radius)
            : chrome.buttonRadius);
    final style = chrome.buttonStyle;
    if (kind != LauncherButtonKind.top) {
      if (style == 'text') {
        bg = Colors.transparent;
      }
      if (style == 'outline') {
        bg = Colors.transparent;
      }
      if (style == 'ghost') {
        bg = c.ghostBg;
      }
    }
    bg = backgroundColor ?? bg;
    fg = foregroundColor ?? fg;
    return Opacity(
      opacity: enabled ? 1 : 0.43,
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(scaledRadius),
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(scaledRadius),
          hoverColor: kind == LauncherButtonKind.primary
              ? c.primaryHover
              : c.ghostHover,
          child: Container(
            constraints: BoxConstraints(
                minWidth: minWidth ?? 0, minHeight: tokens.buttonHeight),
            padding: scaledEdge,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(scaledRadius),
              border: kind == LauncherButtonKind.top ||
                      style == 'text' ||
                      style == 'ghost'
                  ? null
                  : Border.all(color: style == 'outline' ? c.accent : c.line),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                if (icon != null) ...<Widget>[
                  Icon(icon, size: 15, color: fg),
                  if (showLabel) const SizedBox(width: 6),
                ],
                if (showLabel)
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: fg,
                        fontSize: LauncherTheme.of(context)
                            .tokens
                            .font('control', LauncherTokens.control, 'size'),
                        fontWeight: LauncherTheme.of(context)
                            .tokens
                            .fontWeight('control', 600),
                        height: LauncherTheme.of(context)
                            .tokens
                            .font('control', 1.2, 'lineHeight'),
                        letterSpacing: LauncherTheme.of(context)
                            .tokens
                            .font('control', 0, 'letterSpacing'),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class LauncherInputHeight extends StatelessWidget {
  const LauncherInputHeight({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: _DialogSkin.of(context)
            .group('input')
            .number('height', LauncherTheme.of(context).tokens.inputHeight),
        child: child,
      );
}

class LauncherField extends StatelessWidget {
  const LauncherField({
    super.key,
    this.enabled = true,
    this.autoSave = true,
    this.rule,
    this.controller,
    this.hint,
    this.label,
    this.obscure = false,
    this.maxLines = 1,
    this.minLines,
    this.onChanged,
    this.keyboardType,
    this.suffix,
  });

  final TextEditingController? controller;
  final bool enabled;
  final InputRule? rule;
  final bool autoSave;
  final String? hint;
  final String? label;
  final bool obscure;
  final int maxLines;
  final int? minLines;
  final ValueChanged<String>? onChanged;
  final TextInputType? keyboardType;
  final Widget? suffix;

  @override
  Widget build(BuildContext context) {
    final tokens = LauncherTheme.of(context).tokens;
    final validate = rule ?? AutoSaveForm.of(context)?.widget.rules[controller];
    final field = TextField(
      controller: controller,
      enabled: enabled,
      obscureText: obscure,
      maxLines: obscure ? 1 : maxLines,
      minLines: obscure ? 1 : minLines,
      onChanged: (value) {
        onChanged?.call(value);
        if (autoSave) AutoSaveForm.of(context)?.changed();
      },
      keyboardType: keyboardType,
      style: _DialogSkin.of(context).group('input').type(TextStyle(
            color: LauncherTheme.of(context).colors.text,
            fontSize: tokens.font('input', LauncherTokens.field, 'size'),
            fontWeight: tokens.fontWeight('input', 400),
            height: tokens.font('input', 1, 'lineHeight'),
            letterSpacing: tokens.font('input', 0, 'letterSpacing'),
          )),
      textAlign: _DialogSkin.of(context).group('input').alignment(),
      decoration: InputDecoration(
          hintText: hint == null
              ? null
              : _DialogSkin.of(context).group('labels').string(hint!, hint!),
          suffixIcon: suffix),
    );
    final isSingleLine = obscure || (maxLines == 1 && (minLines ?? 1) == 1);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (label != null) ...<Widget>[
          Label(label!),
          const SizedBox(height: 7),
        ],
        isSingleLine ? LauncherInputHeight(child: field) : field,
        if (controller != null && validate != null)
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: controller!,
            builder: (context, value, _) {
              final error = validate(value.text);
              if (error == null) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Semantics(
                    liveRegion: true,
                    child: Small(error,
                        color: LauncherTheme.of(context).colors.bad)),
              );
            },
          ),
      ],
    );
  }
}

/// WPF editable model ComboBox: candidates and arbitrary typed model IDs.
class LauncherModelField extends StatelessWidget {
  const LauncherModelField(
      {super.key,
      required this.controller,
      required this.candidates,
      this.onChanged});
  final TextEditingController controller;
  final List<String> candidates;
  final ValueChanged<String>? onChanged;
  @override
  Widget build(BuildContext context) => LauncherField(
      controller: controller,
      hint: '选择或直接输入模型 ID',
      onChanged: onChanged,
      suffix: candidates.isEmpty
          ? null
          : LauncherMenu<String>(
              tooltip: '选择模型',
              menuWidth: 310,
              onSelected: (value) {
                controller.text = value;
                onChanged?.call(value);
                AutoSaveForm.of(context)?.changed(immediate: true);
              },
              items: [
                for (final value in candidates)
                  LauncherMenuItem(
                      value: value,
                      checked: value == controller.text,
                      child: Text(value))
              ],
              child: const Icon(Icons.expand_more, size: 18),
            ));
}

class LauncherCheckbox extends StatelessWidget {
  const LauncherCheckbox({
    super.key,
    required this.value,
    required this.onChanged,
    required this.label,
    this.enabled = true,
    this.autoSave = true,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final String label;
  final bool enabled;
  final bool autoSave;

  @override
  Widget build(BuildContext context) {
    final theme = LauncherTheme.of(context);
    final c = theme.colors;
    final tokens = theme.tokens;
    final compactSwitch = tokens.checkboxAsSwitch &&
        ThemeFeatureScope.of(context) != null &&
        context.findAncestorWidgetOfExactType<FieldRow>()?.label == label;
    return Opacity(
      opacity: enabled ? 1 : 0.45,
      child: InkWell(
        onTap: enabled && onChanged != null
            ? () {
                onChanged!(!value);
                if (autoSave) {
                  AutoSaveForm.of(context)?.changed(immediate: true);
                }
              }
            : null,
        borderRadius: BorderRadius.circular(tokens.checkboxRadius),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (tokens.checkboxAsSwitch)
                SizedBox(
                  width: tokens.checkboxSize * 1.68,
                  height: tokens.checkboxSize,
                  child: FittedBox(
                    child: CupertinoSwitch(
                      value: value,
                      activeTrackColor: c.accent,
                      onChanged: enabled && onChanged != null
                          ? (v) {
                              onChanged!(v);
                              if (autoSave) {
                                AutoSaveForm.of(context)
                                    ?.changed(immediate: true);
                              }
                            }
                          : null,
                    ),
                  ),
                )
              else
                AnimatedContainer(
                  duration: const Duration(milliseconds: 120),
                  width: tokens.checkboxSize,
                  height: tokens.checkboxSize,
                  decoration: BoxDecoration(
                    color: value ? c.accent : Colors.transparent,
                    border: Border.all(color: value ? c.accent : c.idle),
                    borderRadius: BorderRadius.circular(tokens.checkboxRadius),
                  ),
                  child: value
                      ? Icon(Icons.check,
                          size: tokens.checkboxSize * .75, color: c.bg)
                      : null,
                ),
              if (compactSwitch) Semantics(label: label),
              if (!compactSwitch) SizedBox(width: tokens.checkboxGap),
              if (!compactSwitch)
                Flexible(
                    child: tokens.checkboxAsSwitch
                        ? Text(label,
                            style: TextStyle(
                                color: c.text2,
                                fontSize: tokens.font(
                                    'body', LauncherTokens.body, 'size')))
                        : Small(label, color: c.text2)),
            ],
          ),
        ),
      ),
    );
  }
}

class LauncherCombo extends StatelessWidget {
  const LauncherCombo({
    super.key,
    required this.value,
    required this.items,
    required this.onChanged,
    this.width,
    this.enabled = true,
    this.autoSave = true,
    this.saveBeforeChange = false,
    this.itemLabels = const <String, String>{},
    this.optionBuilder,
  });

  final String value;
  final List<String> items;
  final Map<String, String> itemLabels;
  final Widget Function(String, bool)? optionBuilder;
  final ValueChanged<String?>? onChanged;
  final double? width;
  final bool enabled;
  final bool autoSave;
  final bool saveBeforeChange;

  @override
  Widget build(BuildContext context) {
    final theme = LauncherTheme.of(context);
    final c = theme.colors;
    final tokens = theme.tokens;
    final active = enabled && onChanged != null && items.isNotEmpty;
    final hasValue = items.contains(value);
    return SizedBox(
      width: width,
      height: tokens.dropdownHeight,
      child: Opacity(
        opacity: active ? 1 : .5,
        child: LauncherMenu<String>(
          enabled: active,
          items: [
            for (final item in items)
              LauncherMenuItem(
                  value: item,
                  checked: item == value,
                  child: optionBuilder?.call(item, item == value) ??
                      Text(itemLabels[item] ?? item)),
          ],
          onSelected: (next) async {
            final form = AutoSaveForm.of(context);
            if (saveBeforeChange && form != null) {
              // 厂商切换会更换或清空密钥框，先按原厂商完成提交。
              if (next == value || !await form.flush() || !context.mounted) {
                return;
              }
            }
            onChanged!(next);
            if (autoSave && context.mounted && form != null) {
              form.changed(immediate: true);
              // 下拉菜单关闭时焦点可能回到原输入框。切换厂商是一次明确提交。
              if (saveBeforeChange) await form.flush();
            }
          },
          child: Ink(
            decoration: BoxDecoration(
                color: c.fieldBg,
                border: Border.all(color: c.fieldBorder),
                borderRadius: BorderRadius.circular(tokens.dropdownRadius)),
            padding: EdgeInsets.symmetric(horizontal: tokens.dropdownPadding),
            child: Row(children: [
              Expanded(
                  child: Text(hasValue ? itemLabels[value] ?? value : '请选择',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: hasValue ? c.text : c.dim,
                          fontSize: tokens.font(
                              'input', LauncherTokens.body, 'size')))),
              Icon(Icons.expand_more,
                  size: tokens.font('icon', 16, 'size'), color: c.muted),
            ]),
          ),
        ),
      ),
    );
  }
}

class LauncherExpander extends StatefulWidget {
  const LauncherExpander({
    super.key,
    required this.title,
    required this.child,
    this.initiallyExpanded = false,
    this.trailing,
  });

  final String title;
  final Widget child;
  final bool initiallyExpanded;
  final Widget? trailing;

  @override
  State<LauncherExpander> createState() => _LauncherExpanderState();
}

class _LauncherExpanderState extends State<LauncherExpander> {
  late bool _open = widget.initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    final c = LauncherTheme.of(context).colors;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        InkWell(
          onTap: () => setState(() => _open = !_open),
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              children: <Widget>[
                Expanded(child: ValueText(widget.title, bold: false)),
                if (widget.trailing != null) widget.trailing!,
                const SizedBox(width: 8),
                AnimatedRotation(
                  turns: _open ? 0.5 : 0,
                  duration: const Duration(milliseconds: 160),
                  child:
                      Icon(Icons.keyboard_arrow_down, size: 18, color: c.muted),
                ),
              ],
            ),
          ),
        ),
        AnimatedCrossFade(
          firstChild: const SizedBox(width: double.infinity),
          secondChild: Padding(
            padding: const EdgeInsets.only(top: 12),
            child: widget.child,
          ),
          crossFadeState:
              _open ? CrossFadeState.showSecond : CrossFadeState.showFirst,
          duration: const Duration(milliseconds: 180),
          sizeCurve: Curves.easeOutCubic,
        ),
      ],
    );
  }
}

class PageHeader extends StatelessWidget {
  const PageHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.actions = const <Widget>[],
  });

  final String title;
  final String? subtitle;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final scope = ThemeFeatureScope.of(context);
    if (scope != null) {
      final available = actions
          .where((w) =>
              !(w is RefreshButton &&
                  scope.headerActions.contains('refresh')) &&
              !(w is LauncherButton &&
                  scope.headerActions.contains(w.themeAction)))
          .toList();
      if (available.isEmpty) return const SizedBox.shrink();
      return Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: available);
    }
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        H1(title),
        if (subtitle != null) ...<Widget>[
          const SizedBox(height: 6),
          Small(subtitle!, maxLines: 2),
        ],
      ],
    );
    return LayoutBuilder(builder: (context, constraints) {
      final tokens = LauncherTheme.of(context).tokens;
      double widthOf(Widget action) {
        if (action is! LauncherButton) return 190;
        final painter = TextPainter(
          text: TextSpan(
              text: action.showLabel ? action.label : '',
              style: DefaultTextStyle.of(context).style.copyWith(
                  fontSize: LauncherTokens.control,
                  fontWeight: FontWeight.w600)),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();
        final padding = action.padding ??
            (action.kind == LauncherButtonKind.top
                ? LauncherTokens.padTopButton
                : action.kind == LauncherButtonKind.primary
                    ? LauncherTokens.padPrimary
                    : LauncherTokens.padGhost);
        final width = painter.width +
            _scalePadding(padding, tokens)
                .resolve(Directionality.of(context))
                .horizontal +
            (action.icon == null ? 0 : 21) +
            2;
        return width < (action.minWidth ?? 0) ? action.minWidth! : width;
      }

      final available = constraints.maxWidth - 100;
      final total =
          actions.fold<double>(0, (sum, action) => sum + widthOf(action) + 8);
      final overflow = total > available && actions.length > 1;
      final primary = actions
              .whereType<LauncherButton>()
              .where((a) => a.kind == LauncherButtonKind.primary)
              .firstOrNull ??
          actions.whereType<LauncherButton>().firstOrNull;
      final visible = !overflow
          ? actions
          : <Widget>[
              if (primary != null && widthOf(primary) + 80 <= available)
                primary,
            ];
      final hidden = actions.where((a) => !visible.contains(a)).toList();
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(child: heading),
          if (actions.isNotEmpty) const SizedBox(width: 12),
          for (final action in visible)
            Padding(padding: const EdgeInsets.only(left: 8), child: action),
          if (hidden.isNotEmpty)
            LauncherMenu<int>(
              tooltip: '更多操作',
              menuWidth: 230,
              onSelected: (index) {
                final action = hidden[index];
                if (action is LauncherButton) action.onPressed?.call();
              },
              items: [
                for (var i = 0; i < hidden.length; i++)
                  if (hidden[i] case final LauncherButton action)
                    LauncherMenuItem<int>(
                        value: i,
                        enabled: action.onPressed != null,
                        child: Text(action.label))
                  else
                    LauncherMenuItem<int>(enabled: true, child: hidden[i]),
              ],
              child: const Padding(
                  padding: EdgeInsets.fromLTRB(12, 7, 0, 7),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text('更多'),
                    Icon(Icons.expand_more, size: 18),
                  ])),
            ),
        ],
      );
    });
  }
}

class RefreshButton extends StatelessWidget {
  const RefreshButton({
    super.key,
    required this.onPressed,
    this.label = '刷新',
    this.kind = LauncherButtonKind.ghost,
  });

  final VoidCallback? onPressed;
  final String label;
  final LauncherButtonKind kind;

  @override
  Widget build(BuildContext context) => LauncherButton(
        label,
        icon: Icons.refresh,
        kind: kind,
        onPressed: onPressed,
      );
}

class StatusCard extends StatelessWidget {
  const StatusCard({
    super.key,
    required this.label,
    required this.value,
    this.meta = '',
    this.state = 'idle',
  });

  final String label;
  final String value;
  final String meta;
  final String state;

  @override
  Widget build(BuildContext context) {
    final c = LauncherTheme.of(context).colors;
    final dot = switch (state) {
      'ok' => c.ok,
      'warn' => c.warn,
      'bad' => c.bad,
      _ => c.idle,
    };
    return LauncherCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
              ),
              const SizedBox(width: 8),
              Small(label),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            value,
            style: TextStyle(
              color: c.text,
              fontSize: 19,
              fontWeight: FontWeight.w700,
              height: 1.1,
            ),
          ),
          const SizedBox(height: 5),
          Small(meta.isEmpty ? '—' : meta, maxLines: 1),
        ],
      ),
    );
  }
}

class PageScroll extends StatefulWidget {
  const PageScroll({super.key, required this.child, this.padding});
  final Widget child;
  final EdgeInsetsGeometry? padding;
  @override
  State<PageScroll> createState() => _PageScrollState();
}

class _PageScrollState extends State<PageScroll> {
  final _scroll = ScrollController();
  String? _section;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final section = ThemeFeatureScope.of(context)?.section;
    if (_section == section) return;
    _section = section;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = LauncherTheme.of(context).tokens;
    final viewport = MediaQuery.sizeOf(context);
    final compactDesktop = viewport.width >= 1200 && viewport.height >= 900;
    final basePadding = widget.padding ??
        (viewport.width <= 600
            ? const EdgeInsets.fromLTRB(12, 16, 12, 16)
            : LauncherTokens.pagePadding);
    final pagePadding = compactDesktop
        ? EdgeInsets.fromLTRB(
            basePadding.horizontal / 2, 8, basePadding.horizontal / 2, 8)
        : basePadding;
    return Scrollbar(
      controller: _scroll,
      child: SingleChildScrollView(
        controller: _scroll,
        padding: _section == null
            ? _scalePadding(pagePadding, tokens)
            : const EdgeInsets.fromLTRB(6, 4, 14, 14),
        child: widget.child,
      ),
    );
  }
}

class FieldRow extends StatelessWidget {
  const FieldRow({
    super.key,
    required this.label,
    required this.child,
    this.width,
    this.note,
  });

  final String label;
  final Widget child;
  final double? width;
  final String? note;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      if (constraints.maxWidth < 420) {
        return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Label(label),
              const SizedBox(height: 6),
              child,
              if (note != null) Small(note!),
            ]);
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: width ??
                (ThemeFeatureScope.of(context) == null
                    ? 118
                    : (constraints.maxWidth * .23)
                        .clamp(112.0, 194.0)
                        .toDouble()),
            child: Padding(
              padding: const EdgeInsets.only(top: 9),
              child: Label(label),
            ),
          ),
          Expanded(child: child),
          if (note != null) ...<Widget>[
            const SizedBox(width: 12),
            SizedBox(
              width: 140,
              child: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Small(note!),
              ),
            ),
          ],
        ],
      );
    });
  }
}

/// Modal surface with a bounded, independently scrolling body.
/// Actions stay outside the body so long documents cannot hide confirmation.
class LauncherDialog extends StatelessWidget {
  const LauncherDialog(
      {super.key,
      this.title,
      this.onClose,
      required this.child,
      this.actions = const [],
      this.width = 620,
      this.scrollable = true,
      this.danger = false});
  final Widget? title;
  final VoidCallback? onClose;
  final Widget child;
  final List<Widget> actions;
  final double width;
  final bool scrollable;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final theme = LauncherTheme.of(context);
    final colors = theme.colors;
    final skin = _DialogSkin.of(context);
    if (!skin.isEmpty) return _DialogFrame(this, skin);
    final surface =
        (danger ? colors.popupBg : theme.tokens.dialogSurface ?? colors.popupBg)
            .withValues(alpha: 1);
    final border = danger
        ? colors.cardBorder
        : theme.tokens.dialogBorder ?? colors.cardBorder;
    final available = MediaQuery.sizeOf(context).height -
        MediaQuery.viewInsetsOf(context).bottom -
        32;
    return Dialog(
      backgroundColor: surface,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(16),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
          side: BorderSide(color: border),
          borderRadius: BorderRadius.circular(theme.tokens.dialogCornerBase)),
      child: ConstrainedBox(
        constraints: BoxConstraints(
            maxWidth: width, maxHeight: available.clamp(120, double.infinity)),
        child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (title != null) ...[
                    if (onClose == null)
                      title!
                    else
                      Row(children: [
                        Expanded(child: title!),
                        IconButton(
                            onPressed: onClose,
                            icon: const Icon(Icons.close, size: 18)),
                      ]),
                    const SizedBox(height: 12)
                  ],
                  Flexible(
                      fit: FlexFit.loose,
                      child: scrollable
                          ? SingleChildScrollView(primary: false, child: child)
                          : child),
                  if (actions.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Wrap(
                        alignment: WrapAlignment.end,
                        spacing: 8,
                        runSpacing: 8,
                        children: actions),
                  ],
                ])),
      ),
    );
  }
}

/// 业务提示保留原文，主题自己创建的提示可完整替换。
class LauncherDialogMessage extends StatelessWidget {
  const LauncherDialogMessage(this.body, {super.key, this.retain = false});
  final String body;
  final bool retain;
  @override
  Widget build(BuildContext context) {
    final text = _DialogSkin.of(context).group('body');
    final theme = LauncherTheme.of(context);
    final c = theme.colors;
    return SelectableText(text.caption(body, retain: retain),
        textAlign: text.alignment(),
        style: text.type(TextStyle(
            color: c.text2,
            fontSize: theme.tokens.font('dialog', LauncherTokens.body, 'size'),
            fontWeight: theme.tokens.fontWeight('dialog', 400),
            height: theme.tokens.font('dialog', 1.55, 'lineHeight'),
            letterSpacing: theme.tokens.font('dialog', 0, 'letterSpacing'))));
  }
}

Future<bool> showAppDialog(
  BuildContext context, {
  required String title,
  required String body,
  String confirm = '确定',
  String? cancel = '取消',
  bool danger = false,
  bool retainBody = true,
  String? variant,
  LauncherDialogStyle? style,
}) async {
  final result = await showLauncherDialog<bool>(
    variant: variant ?? (danger ? 'danger' : 'confirm'),
    title: title,
    override: style,
    context: context,
    barrierDismissible: false,
    barrierColor: Colors.black.withValues(alpha: 0.55),
    builder: (dialogContext) {
      return PopScope(
          canPop: false,
          child: LauncherDialog(
              width: 460,
              danger: danger,
              title: H2(title, role: 'dialog'),
              actions: [
                if (cancel != null)
                  LauncherButton(cancel,
                      dialogRole: 'cancel',
                      onPressed: () => Navigator.pop(dialogContext, false)),
                LauncherButton(confirm,
                    kind: LauncherButtonKind.primary,
                    danger: danger,
                    onPressed: () => Navigator.pop(dialogContext, true)),
              ],
              child: LauncherDialogMessage(body, retain: retainBody)));
    },
  );
  return result ?? false;
}

EdgeInsetsGeometry _denseDesktopPadding(
  BuildContext context,
  EdgeInsetsGeometry value,
  LauncherChromeTokens tokens,
) {
  final scaled = _scalePadding(value, tokens);
  final size = MediaQuery.sizeOf(context);
  if (size.width < 1200 || size.height < 900 || scaled is! EdgeInsets) {
    return scaled;
  }
  // Preserve horizontal breathing room while reclaiming vertical space on
  // high-resolution desktop pages.
  return EdgeInsets.fromLTRB(
      scaled.left, scaled.top * 0.82, scaled.right, scaled.bottom * 0.82);
}

EdgeInsetsGeometry _scalePadding(
  EdgeInsetsGeometry value,
  LauncherChromeTokens tokens,
) {
  if ((tokens.spacingScale - 1).abs() < 0.001) return value;
  if (value is EdgeInsets) {
    return EdgeInsets.fromLTRB(
      value.left * tokens.spacingScale,
      value.top * tokens.spacingScale,
      value.right * tokens.spacingScale,
      value.bottom * tokens.spacingScale,
    );
  }
  if (value is EdgeInsetsDirectional) {
    return EdgeInsetsDirectional.fromSTEB(
      value.start * tokens.spacingScale,
      value.top * tokens.spacingScale,
      value.end * tokens.spacingScale,
      value.bottom * tokens.spacingScale,
    );
  }
  return value;
}

List<Shadow>? _textHalo(BuildContext context, Color color) {
  final config = LauncherTheme.of(context).config;
  if (config is! LauncherUiConfig || config.backdrop == '') return null;
  if (config.textHalo != true) return null;
  final darkText = color.computeLuminance() > 0.5;
  return <Shadow>[
    Shadow(
      blurRadius: 4,
      color: darkText
          ? Colors.black.withValues(alpha: 0.40)
          : Colors.white.withValues(alpha: 0.36),
    ),
  ];
}

Future<String?> showAppPrompt(
  BuildContext context, {
  required String title,
  required String label,
  String initial = '',
  int maxLength = 80,
  InputRule? rule,
  String variant = 'prompt',
  LauncherDialogStyle? style,
  String confirm = '确定',
  String cancel = '取消',
}) =>
    showLauncherDialog<String>(
        variant: variant,
        title: title,
        override: style,
        context: context,
        barrierDismissible: false,
        builder: (_) => _AppPromptDialog(
            confirm: confirm,
            cancel: cancel,
            title: title,
            label: label,
            initial: initial,
            maxLength: maxLength,
            rule: rule));

class _AppPromptDialog extends StatefulWidget {
  final String confirm, cancel;
  const _AppPromptDialog(
      {required this.confirm,
      required this.cancel,
      required this.title,
      required this.label,
      required this.initial,
      required this.maxLength,
      required this.rule});
  final InputRule? rule;
  final String title, label, initial;
  final int maxLength;
  @override
  State<_AppPromptDialog> createState() => _AppPromptDialogState();
}

class _AppPromptDialogState extends State<_AppPromptDialog> {
  late final _editor = TextEditingController(text: widget.initial);
  String? get _error => _editor.text.trim().length > widget.maxLength
      ? '最多 ${widget.maxLength} 个字符'
      : widget.rule?.call(_editor.text.trim());
  @override
  void dispose() {
    _editor.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LauncherDialog(
      width: 460,
      title: H2(widget.title),
      actions: [
        LauncherButton(widget.cancel,
            dialogRole: 'cancel', onPressed: () => Navigator.pop(context)),
        LauncherButton(widget.confirm,
            kind: LauncherButtonKind.primary,
            onPressed: _error != null
                ? null
                : () => Navigator.pop(context, _editor.text.trim())),
      ],
      child: TextField(
          controller: _editor,
          textAlign: _DialogSkin.of(context).group('input').alignment(),
          style: _DialogSkin.of(context)
              .group('input')
              .type(Theme.of(context).textTheme.titleMedium!),
          autofocus: true,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            constraints: _DialogSkin.of(context).group('input').has('height')
                ? BoxConstraints(
                    minHeight: _DialogSkin.of(context)
                        .group('input')
                        .number('height', 40))
                : null,
            labelText: _DialogSkin.of(context)
                .group('labels')
                .string(widget.label, widget.label),
            errorText: _error,
          )));
}
