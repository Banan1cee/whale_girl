import 'package:material_ui/material_ui.dart';

import '../data/theme/launcher_theme_package.dart';
import '../ui/tokens/launcher_tokens.dart';

class LauncherTheme extends InheritedWidget {
  const LauncherTheme({
    super.key,
    required this.colors,
    required this.config,
    this.tokens = const LauncherChromeTokens(),
    required super.child,
  });

  final LauncherColors colors;
  final dynamic config;
  final LauncherChromeTokens tokens;

  static LauncherTheme of(BuildContext context) {
    final theme = context.dependOnInheritedWidgetOfExactType<LauncherTheme>();
    assert(theme != null, 'LauncherTheme is missing');
    return theme!;
  }

  @override
  bool updateShouldNotify(LauncherTheme oldWidget) =>
      colors != oldWidget.colors ||
      config != oldWidget.config ||
      tokens != oldWidget.tokens;
}

ThemeData buildLauncherTheme(
  LauncherColors c, {
  LauncherChromeTokens tokens = const LauncherChromeTokens(),
}) {
  final base = ThemeData(
    brightness:
        c.bg.computeLuminance() < 0.5 ? Brightness.dark : Brightness.light,
    useMaterial3: true,
    visualDensity: VisualDensity.compact,
    scaffoldBackgroundColor: c.bg,
    fontFamily: tokens.fontFamily,
    fontFamilyFallback: const <String>[
      'Microsoft YaHei',
      'Segoe UI',
      'Noto Sans CJK SC'
    ],
  );
  return base.copyWith(
    colorScheme: ColorScheme.fromSeed(
      seedColor: c.accent,
      brightness: base.brightness,
      surface: c.cardBg,
      error: c.bad,
    ),
    textTheme: base.textTheme
        .apply(
          bodyColor: c.text,
          displayColor: c.text,
          fontFamily: tokens.fontFamily,
        )
        .copyWith(
          bodyMedium: base.textTheme.bodyMedium?.copyWith(
              fontSize: tokens.font('body', LauncherTokens.body, 'size'),
              height: tokens.font('body', 1.2, 'lineHeight'),
              letterSpacing: tokens.font('body', 0, 'letterSpacing')),
          titleLarge: base.textTheme.titleLarge?.copyWith(
              fontSize: tokens.font('title', 22, 'size'),
              fontWeight: FontWeight.values[
                  (tokens.font('title', 700, 'weight').round() ~/ 100)
                      .clamp(1, 9)],
              height: tokens.font('title', 1.15, 'lineHeight'),
              letterSpacing: tokens.font('title', 0, 'letterSpacing')),
          labelLarge: base.textTheme.labelLarge?.copyWith(
              fontSize: tokens.font('control', LauncherTokens.control, 'size')),
        ),
    dividerColor: c.line,
    iconTheme: IconThemeData(color: c.muted, size: 17),
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    hoverColor: c.hover,
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStatePropertyAll<Color>(c.scrollThumb),
      trackColor: WidgetStatePropertyAll<Color>(Colors.transparent),
      thickness: const WidgetStatePropertyAll<double>(6),
      radius: const Radius.circular(6),
      thumbVisibility: const WidgetStatePropertyAll<bool>(true),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: (tokens.dialogSurface ?? c.popupBg).withValues(alpha: 1),
      surfaceTintColor: Colors.transparent,
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: c.popupBg.withValues(alpha: 1),
      surfaceTintColor: Colors.transparent,
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: c.popupBg.withValues(alpha: 1),
        border: Border.all(color: c.cardBorder),
        borderRadius: BorderRadius.circular(7),
      ),
      textStyle: TextStyle(color: c.text, fontSize: LauncherTokens.small),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
      backgroundColor: c.primaryBg,
      foregroundColor: c.primaryFg,
      minimumSize: Size(0, tokens.buttonHeight),
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.buttonRadius)),
    )),
    outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
      foregroundColor: c.text2,
      minimumSize: Size(0, tokens.buttonHeight),
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.buttonRadius)),
      side: BorderSide(color: c.line),
    )),
    textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
      foregroundColor: c.accent,
      minimumSize: Size(0, tokens.buttonHeight),
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(tokens.buttonRadius)),
    )),
    inputDecorationTheme: InputDecorationTheme(
      filled: tokens.inputStyle == 'filled',
      fillColor: c.fieldBg,
      isDense: true,
      contentPadding: EdgeInsets.symmetric(
          horizontal: 12, vertical: (tokens.inputHeight - 20) / 2),
      hintStyle: TextStyle(
          color: c.dim,
          fontSize: tokens.font('input', LauncherTokens.field, 'size'),
          height: tokens.font('input', 1, 'lineHeight'),
          letterSpacing: tokens.font('input', 0, 'letterSpacing')),
      labelStyle: TextStyle(
          color: c.muted,
          fontSize: tokens.font('input', LauncherTokens.label, 'size')),
      border: tokens.inputStyle == 'underline'
          ? UnderlineInputBorder(borderSide: BorderSide(color: c.fieldBorder))
          : OutlineInputBorder(
              borderRadius: BorderRadius.circular(tokens.inputRadius),
              borderSide: BorderSide(color: c.fieldBorder)),
      enabledBorder: tokens.inputStyle == 'underline'
          ? UnderlineInputBorder(borderSide: BorderSide(color: c.fieldBorder))
          : OutlineInputBorder(
              borderRadius: BorderRadius.circular(tokens.inputRadius),
              borderSide: BorderSide(color: c.fieldBorder)),
      focusedBorder: tokens.inputStyle == 'underline'
          ? UnderlineInputBorder(
              borderSide: BorderSide(color: c.accent, width: 2))
          : OutlineInputBorder(
              borderRadius: BorderRadius.circular(tokens.inputRadius),
              borderSide: BorderSide(color: c.accent)),
    ),
  );
}
