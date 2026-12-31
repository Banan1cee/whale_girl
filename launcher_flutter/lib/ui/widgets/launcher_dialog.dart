part of 'launcher_widgets.dart';

/// 应用弹窗与自绘页共享一个主题，但正文、返回值和权限校验始终由原有业务组件持有。
class _DialogSkin extends InheritedWidget {
  const _DialogSkin(
      {required this.style, required this.id, required super.child});
  final LauncherDialogStyle style;
  final String id;

  static LauncherDialogStyle of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_DialogSkin>()?.style ??
      const LauncherDialogStyle();

  @override
  bool updateShouldNotify(_DialogSkin old) =>
      style != old.style || id != old.id;
}

extension _DialogText on LauncherDialogStyle {
  String caption(String source, {bool retain = false}) {
    final template = string('text');
    if (template.isEmpty) return source;
    if (retain && !template.contains('{text}')) return '$template\n$source';
    return template.replaceAll('{text}', source);
  }

  TextAlign alignment([TextAlign fallback = TextAlign.start]) =>
      switch (string('align')) {
        'start' => TextAlign.start,
        'end' => TextAlign.end,
        'center' => TextAlign.center,
        _ => fallback,
      };

  TextStyle type(TextStyle original) {
    final weight = values['weight'] as num?;
    return original.copyWith(
      fontFamily: values['family'] as String?,
      fontSize: (values['size'] as num?)?.toDouble(),
      color: color('color'),
      height: (values['lineHeight'] as num?)?.toDouble(),
      letterSpacing: (values['letterSpacing'] as num?)?.toDouble(),
      fontStyle: has('italic')
          ? (flag('italic') ? FontStyle.italic : FontStyle.normal)
          : null,
      fontWeight:
          weight == null ? null : FontWeight.values[(weight ~/ 100) - 1],
    );
  }

  IconData? icon([IconData? fallback]) => switch (string('icon')) {
        'none' => null,
        'check' => Icons.check_rounded,
        'close' => Icons.close_rounded,
        'back' => Icons.arrow_back_rounded,
        'next' => Icons.arrow_forward_rounded,
        'save' => Icons.save_outlined,
        'edit' => Icons.edit_outlined,
        'trash' => Icons.delete_outline_rounded,
        'info' => Icons.info_outline_rounded,
        'warning' => Icons.warning_amber_rounded,
        'star' => Icons.star_rounded,
        'heart' => Icons.favorite_rounded,
        'add' => Icons.add_rounded,
        'refresh' => Icons.refresh_rounded,
        'bolt' => Icons.bolt_rounded,
        'download' => Icons.download_rounded,
        'settings' => Icons.settings_outlined,
        'palette' => Icons.palette_outlined,
        'search' => Icons.search_rounded,
        'lock' => Icons.lock_outline_rounded,
        'circle' => Icons.circle,
        _ => fallback
      };

  Color readable(Color foreground, Color background, {double minimum = 4.5}) {
    if (contrastRatio(foreground, background) >= minimum) return foreground;
    return contrastRatio(Colors.white, background) >
            contrastRatio(Colors.black, background)
        ? Colors.white
        : Colors.black;
  }

  LauncherColors palette(LauncherColors parent) {
    final bg = color('surface') ?? parent.popupBg;
    final base =
        (bg.computeLuminance() < .33) == (parent.bg.computeLuminance() < .33)
            ? parent
            : bg.computeLuminance() < .33
                ? LauncherColors.dark()
                : LauncherColors.light();
    final fg = readable(group('body').color('color') ?? base.text, bg);
    final muted = readable(color('muted') ?? base.muted, bg, minimum: 3);
    final accent = color('accent') ?? base.accent;
    final action = group('button').merge(group('confirm'));
    final primary = action.color('surface') ?? accent;
    return base.copyWith(
      accent: accent,
      text: fg,
      text2: fg,
      muted: muted,
      primaryBg: primary,
      primaryFg: readable(action.color('color') ?? base.primaryFg, primary),
      fieldBg: group('input').color('surface') ?? base.fieldBg,
      cardBorder: color('border'),
      fieldBorder: group('input').color('border'),
      line: color('divider'),
      bad: color('dangerColor'),
      popupBg: bg,
      accentDim: accent.withValues(alpha: .09),
      accentSoft: accent.withValues(alpha: .16),
      ghostBg: group('cancel').color('surface') ?? base.ghostBg,
    );
  }

  ThemeData material(LauncherColors colors, LauncherChromeTokens tokens) {
    final base = buildLauncherTheme(colors, tokens: tokens);
    final input = group('input');
    final field = input.color('surface') ?? colors.fieldBg;
    final focus = input.color('focus') ?? colors.accent;
    final ring = input.color('border') ?? colors.fieldBorder;
    final shape =
        BorderRadius.circular(input.number('corner', tokens.inputRadius));
    OutlineInputBorder outline(Color c) => OutlineInputBorder(
        borderRadius: shape,
        borderSide:
            BorderSide(color: c, width: input.number('borderWidth', 1)));
    final body = group('body').type(base.textTheme.bodyMedium!);
    final title = group('title').type(base.textTheme.titleLarge!);
    final text = input.type(TextStyle(color: readable(colors.text, field)));
    return base.copyWith(
      colorScheme: base.colorScheme.copyWith(
          primary: colors.accent,
          onSurface: colors.text,
          onSurfaceVariant: colors.muted,
          surface: colors.popupBg),
      textTheme: base.textTheme.copyWith(
          bodyMedium: body,
          bodyLarge: body,
          titleMedium: base.textTheme.titleMedium?.merge(text),
          titleLarge: title,
          bodySmall: group('caption').type(base.textTheme.bodySmall!)),
      textSelectionTheme: TextSelectionThemeData(
          cursorColor: input.color('cursor') ?? focus,
          selectionColor: focus.withValues(alpha: .22)),
      inputDecorationTheme: base.inputDecorationTheme.copyWith(
        filled: true,
        fillColor: field,
        contentPadding: input.has('padding')
            ? EdgeInsets.all(input.number('padding', 10))
            : null,
        hintStyle: text.copyWith(color: input.color('hint') ?? colors.muted),
        labelStyle: text.copyWith(color: input.color('label') ?? colors.muted),
        floatingLabelStyle: text.copyWith(color: focus),
        border: outline(ring),
        enabledBorder: outline(ring),
        focusedBorder: outline(focus),
      ),
      iconTheme: base.iconTheme.copyWith(color: colors.muted),
      dividerColor: color('divider') ?? colors.line,
    );
  }
}

LauncherDialogStyle _dialogFor(LauncherTheme parent, String id,
    {String? title}) {
  final tokens = parent.tokens;
  return tokens.dialogStyle.resolve(id,
      title: title,
      dark: tokens.dialogPreferences.dark ??
          parent.colors.bg.computeLuminance() < .5);
}

/// 所有桌面弹窗走同一条路由，避免不同页面各自覆盖遮罩、动效或明暗状态。
Future<T?> showLauncherDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  required String variant,
  String? title,
  bool barrierDismissible = true,
  Color? barrierColor,
  LauncherDialogStyle? override,
}) {
  final parent = LauncherTheme.of(context);
  final tokens = parent.tokens;
  final prefs = tokens.dialogPreferences;
  final resolved = override?.resolve(variant,
      title: title,
      dark: prefs.dark ?? parent.colors.bg.computeLuminance() < .5);
  final style = _dialogFor(parent, variant, title: title)
      .merge(resolved ?? const LauncherDialogStyle());
  if (resolved != null && !resolved.isEmpty) style.checkContrast();
  if (style.isEmpty && !prefs.still) {
    return showDialog<T>(
        context: context,
        barrierDismissible: barrierDismissible,
        barrierColor: barrierColor,
        builder: builder);
  }
  final scene = _DialogScene(
      context, parent, variant, style, barrierColor ?? Colors.black54);
  return showGeneralDialog<T>(
      context: context,
      barrierDismissible: barrierDismissible,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: scene.mask,
      transitionDuration: scene.duration,
      pageBuilder: (ctx, _, __) =>
          SafeArea(child: scene.content(ctx, Builder(builder: builder))),
      transitionBuilder: (context, animation, secondary, child) =>
          scene.transition(animation, child));
}

class _DialogScene {
  _DialogScene(BuildContext context, this.parent, this.variant, this.style,
      Color fallback)
      : scale = MediaQuery.textScalerOf(context) {
    motion = style.string('motion', 'scale');
    still = motion == 'none' ||
        parent.tokens.dialogPreferences.still ||
        MediaQuery.disableAnimationsOf(context);
    duration = Duration(
        milliseconds: still ? 0 : style.number('duration', 180).round());
    final base = style.color('barrier') ?? fallback;
    mask = base.withValues(
        alpha: style.number('barrierOpacity',
            style.has('barrier') && base.a == 1 ? .46 : base.a));
  }
  final LauncherTheme parent;
  final String variant;
  final LauncherDialogStyle style;
  final TextScaler scale;
  late final String motion;
  late final bool still;
  late final Duration duration;
  late final Color mask;

  Widget content(BuildContext ctx, Widget child) {
    final colors = style.palette(parent.colors);
    final tokens = parent.tokens.forDialog(style);
    final data = style.material(colors, tokens);
    return LauncherTheme(
        colors: colors,
        config: parent.config,
        tokens: tokens,
        child: Theme(
            data: data,
            child: _DialogSkin(
                style: style,
                id: variant,
                child: MediaQuery(
                    data: MediaQuery.of(ctx)
                        .copyWith(textScaler: scale, disableAnimations: still),
                    child: DefaultTextStyle(
                        style: data.textTheme.bodyMedium!, child: child)))));
  }

  Widget transition(Animation<double> animation, Widget child) {
    if (still || duration == Duration.zero) return child;
    final progress = animation.drive(CurveTween(curve: Curves.easeOutCubic));
    final offset = switch (motion) {
      'slideUp' => const Offset(0, .045),
      'slideDown' => const Offset(0, -.045),
      'slideLeft' => const Offset(.05, 0),
      'slideRight' => const Offset(-.05, 0),
      _ => Offset.zero,
    };
    final moving = motion == 'scale'
        ? ScaleTransition(
            scale: Tween<double>(begin: .95, end: 1).animate(progress),
            child: child)
        : offset == Offset.zero
            ? child
            : SlideTransition(
                position: Tween<Offset>(begin: offset, end: Offset.zero)
                    .animate(progress),
                child: child);
    return FadeTransition(opacity: progress, child: moving);
  }
}

/// 只覆盖当前页面。市场条款打开时仍然可以点侧栏切换页面。
class LauncherPaneDialog extends StatelessWidget {
  const LauncherPaneDialog(
      {super.key,
      required this.variant,
      required this.title,
      required this.message,
      required this.action});
  final String variant, title, message;
  final LauncherButton action;
  @override
  Widget build(BuildContext context) {
    final parent = LauncherTheme.of(context);
    final skin = _dialogFor(parent, variant, title: title);
    const barrier = Color(0x99000000);
    if (skin.isEmpty) {
      return Stack(fit: StackFit.expand, children: [
        const ModalBarrier(dismissible: false, color: barrier),
        Center(
            child: SingleChildScrollView(
                child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 560),
                        child: LauncherCard(
                            color: (parent.tokens.dialogSurface ??
                                    parent.colors.popupBg)
                                .withValues(alpha: 1),
                            child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  H2(title),
                                  const SizedBox(height: 12),
                                  Small(message),
                                  const SizedBox(height: 12),
                                  action
                                ]))))))
      ]);
    }
    final scene = _DialogScene(context, parent, variant, skin, barrier);
    final dialog = scene.content(
        context,
        LauncherDialog(
            width: 560,
            title: H2(title),
            actions: [action],
            child: LauncherDialogMessage(message, retain: true)));
    return Stack(fit: StackFit.expand, children: [
      ModalBarrier(dismissible: false, color: scene.mask),
      TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1),
          duration: scene.duration,
          child: dialog,
          builder: (context, value, child) =>
              scene.transition(AlwaysStoppedAnimation(value), child!))
    ]);
  }
}

class _DialogAction extends InheritedWidget {
  const _DialogAction({required this.danger, required super.child});
  final bool danger;

  @override
  bool updateShouldNotify(_DialogAction old) => old.danger != danger;
}

class _SkinnedDialogButton extends StatelessWidget {
  const _SkinnedDialogButton(this.source, this.skin);
  final LauncherButton source;
  final LauncherDialogStyle skin;

  @override
  Widget build(BuildContext context) {
    final theme = LauncherTheme.of(context);
    final c = theme.colors, t = theme.tokens;
    final action = context.dependOnInheritedWidgetOfExactType<_DialogAction>();
    final primary = source.kind == LauncherButtonKind.primary;
    final danger = source.danger || (primary && action?.danger == true);
    final cancel = !primary &&
        const {'取消', '返回', '关闭', '放弃', '稍后', '暂不更新', '暂不安装', '跳过本批'}
            .contains(source.label);
    final role = source.dialogRole ??
        (danger
            ? 'danger'
            : primary
                ? 'confirm'
                : cancel
                    ? 'cancel'
                    : 'button');
    final actions = skin.group('actions');
    final style = skin
        .group('button')
        .merge(skin.group(role))
        .merge(actions.group(source.label))
        .merge(source.themeAction == null
            ? const LauncherDialogStyle()
            : actions.group(source.themeAction!));
    final disabled = source.onPressed == null;
    final fill = style.color('surface') ??
        source.backgroundColor ??
        (danger && primary
            ? c.bad
            : primary
                ? c.primaryBg
                : c.ghostBg);
    final bg = disabled ? style.color('disabled') ?? fill : fill;
    final fg = style.color('color') ??
        source.foregroundColor ??
        (primary
            ? c.primaryFg
            : danger
                ? c.bad
                : c.text2);
    final concrete = Color.alphaBlend(bg, c.popupBg);
    final color = disabled && style.has('disabledColor')
        ? style.color('disabledColor')!
        : skin.readable(fg, concrete);
    final radius =
        style.number('corner', source.borderRadius ?? t.buttonRadius);
    final shape = BorderRadius.circular(radius);
    final outline = style.number('borderWidth', 1);
    final icon = style.icon(source.icon);
    final trailing = style.string('iconPosition') == 'end';
    final glyph = icon == null
        ? null
        : Icon(icon,
            color: style.color('iconColor') ?? color,
            size: style.number('iconSize', 16));
    final translated = skin.group('labels').string(source.label, source.label);
    final name = style.caption(translated);
    final showLabel = source.showLabel || icon == null || style.has('text');
    final font = style
        .type(TextStyle(
            fontSize: t.font('control', LauncherTokens.control, 'size'),
            fontWeight: t.fontWeight('control', 600),
            height: t.font('control', 1.2, 'lineHeight')))
        .copyWith(color: color);
    final edge = style.has('padding')
        ? EdgeInsets.symmetric(
            horizontal: style.number('padding', 16),
            vertical: style.number('padding', 16) * .4)
        : _scalePadding(
            source.padding ??
                (primary ? LauncherTokens.padPrimary : LauncherTokens.padGhost),
            t);
    final minSize = style.number('minWidth', source.minWidth ?? 0);
    final widget = Opacity(
      opacity: disabled && !style.has('disabled') && !style.has('disabledColor')
          ? 0.46
          : 1,
      child: Material(
        color: bg,
        borderRadius: shape,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: source.onPressed,
          borderRadius: shape,
          hoverColor:
              style.color('hover') ?? (primary ? c.primaryHover : c.ghostHover),
          highlightColor: style.color('pressed') ?? c.accentSoft,
          focusColor: style.color('focus') ?? c.accentSoft,
          child: CustomPaint(
              foregroundPainter: _DialogEdgePainter(
                  style.string('borderStyle', 'solid'),
                  style.color('border') ?? c.line,
                  outline,
                  radius),
              child: Container(
                constraints: BoxConstraints(
                    minWidth: minSize,
                    minHeight: style.number('height', t.buttonHeight)),
                padding: edge,
                child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: switch (style.string('align')) {
                      'start' => MainAxisAlignment.start,
                      'end' => MainAxisAlignment.end,
                      _ => MainAxisAlignment.center
                    },
                    children: [
                      if (glyph != null && !trailing) ...[
                        glyph,
                        if (showLabel) const SizedBox(width: 6)
                      ],
                      if (showLabel)
                        Flexible(
                            child: Text(name,
                                style: font,
                                maxLines: 2,
                                textAlign: style.alignment(TextAlign.center),
                                overflow: TextOverflow.ellipsis)),
                      if (glyph != null && trailing) ...[
                        if (showLabel) const SizedBox(width: 6),
                        glyph
                      ],
                    ]),
              )),
        ),
      ),
    );
    if (name == source.label && source.showLabel) return widget;
    return Tooltip(
        message: source.label,
        child: Semantics(label: source.label, child: widget));
  }
}

class _DialogEdgePainter extends CustomPainter {
  const _DialogEdgePainter(this.style, this.border, this.width, this.radius);
  final String style;
  final Color border;
  final double width, radius;
  @override
  void paint(Canvas canvas, Size size) {
    if (width <= 0 || style == 'none' || size.isEmpty) return;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..color = border
      ..strokeWidth = width;
    final outer =
        RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius));
    if (style == 'double') {
      paint.strokeWidth = width * .33;
      canvas.drawRRect(outer.deflate(width / 6), paint);
      canvas.drawRRect(outer.deflate(width * 5 / 6), paint);
    } else if (style == 'dotted' || style == 'dashed') {
      final line = Path()..addRRect(outer.deflate(width / 2));
      final path = Path();
      final dot = style == 'dotted';
      paint.strokeCap = StrokeCap.round;
      for (final metric in line.computeMetrics()) {
        final step = math.max(3.0, width * (dot ? 2.5 : 6));
        for (double position = 0; position < metric.length; position += step) {
          path.addPath(
              metric.extractPath(
                  position, position + (dot ? 0.01 : step * .52)),
              Offset.zero);
        }
      }
      canvas.drawPath(path, paint);
    } else {
      canvas.drawRRect(outer.deflate(width / 2), paint);
    }
  }

  @override
  bool shouldRepaint(_DialogEdgePainter old) =>
      border != old.border ||
      width != old.width ||
      radius != old.radius ||
      style != old.style;
}

class _DialogFrame extends StatelessWidget {
  const _DialogFrame(this.source, this.skin);
  final LauncherDialog source;
  final LauncherDialogStyle skin;

  Widget _band(String role, Widget content) {
    final group = skin.group(role);
    if (group.isEmpty) return content;
    final thickness = group.number('borderWidth', group.has('border') ? 1 : 0);
    return Container(
      padding: EdgeInsets.all(group.number('padding', 0)),
      decoration: BoxDecoration(
          color: group.color('surface'),
          borderRadius: BorderRadius.circular(group.number('corner', 0)),
          border: thickness == 0
              ? null
              : Border.all(
                  color: group.color('border') ?? Colors.transparent,
                  width: thickness)),
      child: content,
    );
  }

  Widget _heading(BuildContext context, Widget original) {
    if (original is! H2 && original is! Text) return original;
    final title = skin.group('title');
    final text = original is H2 ? original.text : (original as Text).data;
    if (text == null) return original;
    final label = title.caption(
        source.danger ? text : skin.group('labels').string(text, text),
        retain: source.danger);
    final icon = title.icon();
    final color = LauncherTheme.of(context).colors.text;
    final style = title.type(Theme.of(context).textTheme.titleLarge!.copyWith(
        fontSize: LauncherTokens.h2,
        color: color,
        fontWeight: FontWeight.w700));
    final widget =
        Text(label, style: style, textAlign: title.alignment(), softWrap: true);
    if (icon == null) return widget;
    return Row(children: [
      Icon(icon,
          size: title.number('iconSize', 20),
          color: title.color('iconColor') ?? style.color),
      const SizedBox(width: 9),
      Expanded(child: widget)
    ]);
  }

  Widget _header(BuildContext context) {
    final heading = _heading(context, source.title!);
    if (source.onClose == null) return heading;
    return LayoutBuilder(
        builder: (context, bounds) => Row(children: [
              Expanded(child: heading),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: bounds.maxWidth * .4),
                child: LauncherButton('关闭',
                    icon: Icons.close,
                    showLabel: false,
                    themeAction: 'close',
                    dialogRole: 'button',
                    minWidth: 0,
                    padding: const EdgeInsets.all(5),
                    onPressed: source.onClose),
              ),
            ]));
  }

  Widget _actions(BuildContext context) {
    final ordered = skin.flag('reverse')
        ? source.actions.reversed.toList()
        : source.actions;
    final gap = skin.number('actionGap', 8);
    final align = switch (skin.string('actionAlign')) {
      'start' => WrapAlignment.start,
      'center' => WrapAlignment.center,
      'spaceBetween' => WrapAlignment.spaceBetween,
      'spaceAround' => WrapAlignment.spaceAround,
      _ => WrapAlignment.end,
    };
    return _DialogAction(
        danger: source.danger,
        child: LayoutBuilder(builder: (context, bounds) {
          final layout = skin.string('layout');
          if (layout == 'wrap' || layout.isEmpty) {
            return Wrap(
                alignment: align,
                spacing: gap,
                runSpacing: gap,
                children: ordered);
          }
          if (layout == 'stack' ||
              bounds.maxWidth <
                  ordered.length * 124 + (ordered.length - 1) * gap) {
            return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, item) in ordered.indexed) ...[
                    if (i > 0) SizedBox(height: gap),
                    item
                  ]
                ]);
          }
          return Row(children: [
            for (final (i, item) in ordered.indexed) ...[
              if (i > 0) SizedBox(width: gap),
              Expanded(child: item)
            ]
          ]);
        }));
  }

  @override
  Widget build(BuildContext context) {
    final theme = LauncherTheme.of(context);
    final tokens = theme.tokens;
    final solid =
        tokens.dialogPreferences.solid || MediaQuery.highContrastOf(context);
    final surface = skin.color('surface') ?? theme.colors.popupBg;
    final alpha =
        solid ? 1.0 : skin.number('opacity', math.max(.72, surface.a));
    final blur = solid ? 0.0 : skin.number('blur', 0);
    final end = skin.color('surfaceEnd');
    final radius = skin.number('corner', tokens.dialogCornerBase);
    final gap = skin.number('gap', 14);
    final size = MediaQuery.sizeOf(context);
    final inset = math.min(
        skin.number('inset', 16), math.min(size.width, size.height) * .14);
    final available = MediaQuery.sizeOf(context).height -
        MediaQuery.viewInsetsOf(context).vertical -
        2 * inset;
    final pad =
        math.min(skin.number('padding', 20), math.max(4.0, available * .08));
    final width = skin.number('width', source.width);
    final divider = skin.number('dividerWidth', skin.has('divider') ? 1 : 0);

    final content = Padding(
        padding: EdgeInsets.all(skin.number('bodyPadding', 0)),
        child: source.child);
    final edge = skin.number('borderWidth', 1);
    final elevation = skin.number('elevation', 16);
    final position = switch (skin.string('position')) {
      'left' => Alignment.centerLeft,
      'right' => Alignment.centerRight,
      'top' => Alignment.topCenter,
      'topLeft' => Alignment.topLeft,
      'topRight' => Alignment.topRight,
      'bottomLeft' => Alignment.bottomLeft,
      'bottomRight' => Alignment.bottomRight,
      'bottom' => Alignment.bottomCenter,
      _ => Alignment.center,
    };
    final px = skin.number('stripeWidth', 0);
    final stripe = skin.string('anchor', 'top');
    final shape = BorderRadius.circular(radius);
    Widget pane = DecoratedBox(
      decoration: BoxDecoration(
          color: end == null ? surface.withValues(alpha: alpha) : null,
          gradient: end == null
              ? null
              : LinearGradient(
                  transform: GradientRotation(
                      skin.number('angle', 45) * math.pi / 180),
                  colors: [
                      surface.withValues(alpha: alpha),
                      end.withValues(alpha: alpha)
                    ])),
      child: Stack(children: [
        Padding(
            padding: EdgeInsets.all(pad),
            child: LayoutBuilder(builder: (context, bounds) {
              // 窗口变矮或键盘弹出时为正文保留空间，操作区独立滚动。
              final height = bounds.maxHeight;
              final space = math.min(gap, height * .045);
              final titleSpace =
                  math.min(skin.number('titleGap', gap), height * .055);
              final compact = source.scrollable && height < 380;
              final rule = ColoredBox(
                  color: skin.color('divider') ?? theme.colors.line,
                  child: SizedBox(height: math.min(divider, height * .018)));
              final heading = source.title == null
                  ? null
                  : _band('header', _header(context));
              final header = <Widget>[
                if (heading != null) ...[
                  if (compact)
                    heading
                  else
                    ConstrainedBox(
                        constraints: BoxConstraints(maxHeight: height * .29),
                        child: SingleChildScrollView(
                            primary: false, child: heading)),
                  SizedBox(height: titleSpace),
                  if (divider > 0) ...[rule, SizedBox(height: space)],
                ]
              ];
              return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!compact) ...header,
                    Flexible(
                        child: source.scrollable
                            ? SingleChildScrollView(
                                primary: false,
                                child: compact
                                    ? Column(
                                        mainAxisSize: MainAxisSize.min,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [...header, content])
                                    : content)
                            : content),
                    if (source.actions.isNotEmpty) ...[
                      SizedBox(height: space),
                      if (divider > 0) ...[rule, SizedBox(height: space)],
                      ConstrainedBox(
                          constraints: BoxConstraints(
                              maxHeight: height * (compact ? .46 : .35)),
                          child: SingleChildScrollView(
                              primary: false,
                              child: _band('footer', _actions(context))))
                    ]
                  ]);
            })),
        if (px > 0)
          Positioned.fill(
              child: IgnorePointer(
                  child: Align(
                      alignment: switch (stripe) {
                        'left' => Alignment.centerLeft,
                        'right' => Alignment.centerRight,
                        'bottom' => Alignment.bottomCenter,
                        _ => Alignment.topCenter
                      },
                      child: Container(
                          color: skin.color('stripe') ?? theme.colors.accent,
                          height: {'top', 'bottom'}.contains(stripe)
                              ? px
                              : double.infinity,
                          width: {'left', 'right'}.contains(stripe)
                              ? px
                              : double.infinity)))),
      ]),
    );
    if (blur > 0 && (alpha < 1)) {
      pane = BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur), child: pane);
    }
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      shadowColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      alignment: position,
      insetPadding: EdgeInsets.all(inset),
      clipBehavior: Clip.none,
      constraints: BoxConstraints(
          minWidth: 0, maxWidth: width, maxHeight: math.max(100.0, available)),
      child: DecoratedBox(
        decoration: BoxDecoration(borderRadius: shape, boxShadow: [
          if (elevation > 0)
            BoxShadow(
                color: (skin.color('shadow') ?? Colors.black)
                    .withValues(alpha: skin.number('shadowOpacity', .22)),
                blurRadius: elevation * 1.8,
                offset: Offset(0, elevation * .55))
        ]),
        child: CustomPaint(
            foregroundPainter: _DialogEdgePainter(
                skin.string('borderStyle', 'solid'),
                skin.color('border') ?? theme.colors.cardBorder,
                edge,
                radius),
            child: ClipRRect(borderRadius: shape, child: pane)),
      ),
    );
  }
}
