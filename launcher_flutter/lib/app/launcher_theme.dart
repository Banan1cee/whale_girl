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
    textTheme: base.textTheme.apply(
      bodyColor: c.text,
      displayColor: c.text,
      fontFamily: tokens.fontFamily,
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
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: c.fieldBg,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      hintStyle: TextStyle(color: c.dim, fontSize: LauncherTokens.field),
      labelStyle: TextStyle(color: c.muted, fontSize: LauncherTokens.label),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(
          tokens.radius(LauncherTokens.radiusField),
        ),
        borderSide: BorderSide(color: c.fieldBorder),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(
          tokens.radius(LauncherTokens.radiusField),
        ),
        borderSide: BorderSide(color: c.fieldBorder),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(
          tokens.radius(LauncherTokens.radiusField),
        ),
        borderSide: BorderSide(color: c.accent),
      ),
    ),
  );
}
