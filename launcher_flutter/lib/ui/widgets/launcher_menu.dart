part of 'launcher_widgets.dart';

class LauncherMenuItem<T> {
  const LauncherMenuItem(
      {this.value, required this.child, this.checked, this.enabled = true});
  const LauncherMenuItem.divider()
      : value = null,
        child = null,
        checked = null,
        enabled = false;

  final T? value;
  final Widget? child;
  final bool? checked;
  final bool enabled;
}

class LauncherMenu<T> extends StatefulWidget {
  const LauncherMenu(
      {super.key,
      required this.items,
      required this.onSelected,
      required this.child,
      this.tooltip,
      this.menuWidth,
      this.enabled = true});

  final List<LauncherMenuItem<T>> items;
  final ValueChanged<T> onSelected;
  final Widget child;
  final String? tooltip;
  final double? menuWidth;
  final bool enabled;

  @override
  State<LauncherMenu<T>> createState() => _LauncherMenuState<T>();
}

class _LauncherMenuState<T> extends State<LauncherMenu<T>> {
  bool _open = false;

  Future<void> _show() async {
    if (_open) return;
    final theme = LauncherTheme.of(context);
    final box = context.findRenderObject()! as RenderBox;
    final overlay =
        Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
    final anchor = box.localToGlobal(Offset.zero, ancestor: overlay) & box.size;
    final skin = _dialogFor(theme, 'menu');
    final menu = skin.group('menu');
    final palette = skin.isEmpty ? theme.colors : skin.palette(theme.colors);
    final reduced = MediaQuery.disableAnimationsOf(context) ||
        theme.tokens.dialogPreferences.still ||
        skin.string('motion') == 'none';
    final entries = widget.items;
    final width = widget.menuWidth ?? anchor.width;
    final initial =
        entries.where((e) => e.checked == true && e.enabled).firstOrNull ??
            entries.where((e) => e.enabled).firstOrNull;
    setState(() => _open = true);
    final result = await showGeneralDialog<T>(
      context: context,
      useRootNavigator: false,
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: Colors.transparent,
      transitionDuration: Duration(
          milliseconds: reduced ? 0 : skin.number('duration', 120).round()),
      pageBuilder: (context, animation, secondary) => LauncherTheme(
        colors: palette,
        tokens: theme.tokens,
        config: theme.config,
        child: LayoutBuilder(builder: (context, bounds) {
          final c = palette;
          final maxWidth = math.max(0.0, bounds.maxWidth - 16);
          final panelWidth =
              width.clamp(math.min(168.0, maxWidth), maxWidth).toDouble();
          final below = bounds.maxHeight - anchor.bottom - 13;
          final above = anchor.top - 13;
          final up =
              below < math.min(entries.length * 40 + 14, 320) && above > below;
          final height = (up ? above : below).clamp(0.0, 360.0);
          final radius = BorderRadius.circular(menu.number('corner',
              skin.number('corner', theme.tokens.dropdownRadius + 4)));
          final border =
              menu.number('borderWidth', skin.number('borderWidth', 1));
          return Stack(children: [
            Positioned(
                left: anchor.left
                    .clamp(8.0, math.max(8.0, bounds.maxWidth - panelWidth - 8))
                    .toDouble(),
                top: up ? null : anchor.bottom + 5,
                bottom: up ? bounds.maxHeight - anchor.top + 5 : null,
                width: panelWidth,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: height),
                  child: DecoratedBox(
                    decoration: BoxDecoration(borderRadius: radius, boxShadow: [
                      BoxShadow(
                          color: (menu.color('shadow') ??
                                  skin.color('shadow') ??
                                  Colors.black)
                              .withValues(
                                  alpha: skin.number('shadowOpacity', .14)),
                          blurRadius: menu.number(
                              'elevation', skin.number('elevation', 18)),
                          offset: const Offset(0, 5))
                    ]),
                    child: Material(
                      color: menu.color('surface') ?? c.popupBg,
                      surfaceTintColor: Colors.transparent,
                      clipBehavior: Clip.antiAlias,
                      shape: RoundedRectangleBorder(
                          borderRadius: radius,
                          side: border == 0
                              ? BorderSide.none
                              : BorderSide(
                                  color: menu.color('border') ?? c.cardBorder,
                                  width: border)),
                      child: Shortcuts(
                        shortcuts: const {
                          SingleActivator(LogicalKeyboardKey.arrowDown):
                              NextFocusIntent(),
                          SingleActivator(LogicalKeyboardKey.arrowUp):
                              PreviousFocusIntent(),
                        },
                        child: SingleChildScrollView(
                          padding: EdgeInsets.all(menu.number('padding', 6)),
                          child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (final entry in entries)
                                  if (entry.child == null)
                                    Divider(height: 11, color: c.line)
                                  else
                                    _LauncherMenuRow(
                                      checked: entry.checked,
                                      autofocus: entry == initial,
                                      onTap: entry.enabled
                                          ? () => Navigator.pop(
                                              context, entry.value)
                                          : null,
                                      child: entry.child!,
                                    ),
                              ]),
                        ),
                      ),
                    ),
                  ),
                )),
          ]);
        }),
      ),
    );
    if (!mounted) return;
    setState(() => _open = false);
    if (result != null && widget.enabled) {
      widget.onSelected(result);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = LauncherTheme.of(context);
    final enabled = widget.enabled && widget.items.isNotEmpty;
    final button = Material(
      color: Colors.transparent,
      textStyle: DefaultTextStyle.of(context).style,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(theme.tokens.dropdownRadius),
        side: _open ? BorderSide(color: theme.colors.accent) : BorderSide.none,
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(theme.tokens.dropdownRadius),
        hoverColor: theme.colors.hover,
        focusColor: theme.colors.accentSoft,
        onTap: enabled ? _show : null,
        child: Semantics(button: true, expanded: _open, child: widget.child),
      ),
    );
    return widget.tooltip == null
        ? button
        : Tooltip(message: widget.tooltip!, child: button);
  }
}

class _LauncherMenuRow extends StatelessWidget {
  const _LauncherMenuRow(
      {required this.checked,
      required this.autofocus,
      required this.onTap,
      required this.child});
  final bool? checked;
  final bool autofocus;
  final VoidCallback? onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = LauncherTheme.of(context);
    final c = theme.colors;
    final tokens = theme.tokens;
    final selected = checked == true;
    final menu = _dialogFor(theme, 'menu').group('menu');
    final radius = BorderRadius.circular(LauncherTokens.radiusComboItem);
    return Semantics(
        selected: checked,
        child: Ink(
          decoration: BoxDecoration(
              color: selected ? menu.color('selected') ?? c.accentSoft : null,
              borderRadius: radius),
          child: InkWell(
            onTap: onTap,
            autofocus: autofocus,
            onFocusChange: (focused) {
              if (focused && context.mounted) {
                Scrollable.ensureVisible(context, alignment: .5);
              }
            },
            hoverColor: menu.color('hover') ?? c.hover,
            focusColor: c.accent.withValues(alpha: .10),
            borderRadius: radius,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              child: Row(children: [
                if (checked != null) ...[
                  SizedBox(
                      width: 18,
                      child: selected
                          ? Icon(Icons.check_rounded, size: 16, color: c.accent)
                          : null),
                  const SizedBox(width: 6),
                ],
                Expanded(
                    child: DefaultTextStyle.merge(
                  textAlign: menu.alignment(),
                  style: menu.type(TextStyle(
                      color: onTap == null ? c.dim : c.text,
                      fontSize:
                          tokens.font('menu', LauncherTokens.body, 'size'),
                      fontWeight: selected
                          ? FontWeight.w600
                          : tokens.fontWeight('menu', 400))),
                  child: child,
                )),
              ]),
            ),
          ),
        ));
  }
}
