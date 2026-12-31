import 'package:flutter/painting.dart';

class LauncherTokens {
  const LauncherTokens._();

  static const double minWindowWidth = 880;
  static const double minWindowHeight = 508;
  static const double topBarHeight = 58;
  static const double bottomBarHeight = 30;
  static const double sidebarWidth = 186;
  static const double compactSidebarWidth = 68;
  static const double compactBreakpoint = 1040;

  static const double h1 = 30;
  static const double h2 = 15;
  static const double label = 12;
  static const double small = 11;
  static const double value = 13.5;
  static const double body = 12.5;
  static const double control = 12;
  static const double field = 12.5;

  static const double radiusChip = 9;
  static const double radiusCard = 18;
  static const double radiusButton = 10;
  static const double radiusTopButton = 8;
  static const double radiusField = 8;
  static const double radiusNav = 10;
  static const double radiusComboItem = 7;
  static const double radiusDialog = 14;

  static const EdgeInsets padChip = EdgeInsets.symmetric(horizontal: 11);
  static const EdgeInsets padPrimary =
      EdgeInsets.symmetric(horizontal: 16, vertical: 9);
  static const EdgeInsets padGhost =
      EdgeInsets.symmetric(horizontal: 14, vertical: 7);
  static const EdgeInsets padTopButton =
      EdgeInsets.symmetric(horizontal: 10, vertical: 5);
  static const EdgeInsets pagePadding = EdgeInsets.fromLTRB(28, 20, 32, 16);
  static const EdgeInsets statusPagePadding =
      EdgeInsets.fromLTRB(24, 18, 24, 16);
}

class LauncherColors {
  const LauncherColors({
    required this.bg,
    required this.bgDeep,
    required this.bgNav,
    required this.bgTop,
    required this.bgFoot,
    required this.bgContent,
    required this.cardBg,
    required this.cardBorder,
    required this.line,
    required this.lineSoft,
    required this.text,
    required this.text2,
    required this.muted,
    required this.dim,
    required this.accent,
    required this.accentDim,
    required this.accentSoft,
    required this.ok,
    required this.warn,
    required this.bad,
    required this.idle,
    required this.primaryBg,
    required this.primaryFg,
    required this.primaryHover,
    required this.ghostBg,
    required this.ghostHover,
    required this.hover,
    required this.fieldBg,
    required this.fieldBorder,
    required this.popupBg,
    required this.chipBg,
    required this.surface3,
    required this.topButtonHover,
    required this.scrollThumb,
    required this.backdropTint,
  });

  final Color bg;
  final Color bgDeep;
  final Color bgNav;
  final Color bgTop;
  final Color bgFoot;
  final Color bgContent;
  final Color cardBg;
  final Color cardBorder;
  final Color line;
  final Color lineSoft;
  final Color text;
  final Color text2;
  final Color muted;
  final Color dim;
  final Color accent;
  final Color accentDim;
  final Color accentSoft;
  final Color ok;
  final Color warn;
  final Color bad;
  final Color idle;
  final Color primaryBg;
  final Color primaryFg;
  final Color primaryHover;
  final Color ghostBg;
  final Color ghostHover;
  final Color hover;
  final Color fieldBg;
  final Color fieldBorder;
  final Color popupBg;
  final Color chipBg;
  final Color surface3;
  final Color topButtonHover;
  final Color scrollThumb;
  final Color backdropTint;

  factory LauncherColors.dark() => LauncherColors(
        bg: _color('#FF080C12'),
        bgDeep: _color('#FF05080D'),
        bgNav: _color('#E6080C12'),
        bgTop: _color('#F20C121A'),
        bgFoot: _color('#F20C121A'),
        bgContent: _color('#FF080C12'),
        cardBg: _color('#FF0F151E'),
        cardBorder: _color('#FF243140'),
        line: _color('#FF202B38'),
        lineSoft: _color('#FF1A2430'),
        text: _color('#FFF4F7FA'),
        text2: _color('#FFC3CDDA'),
        muted: _color('#FF98A6B8'),
        dim: _color('#FF7E8CA0'),
        accent: _color('#FF86ADFF'),
        accentDim: _color('#FF1A2A47'),
        accentSoft: _color('#FF1A2A47'),
        ok: _color('#FF48E3A1'),
        warn: _color('#FFFFC266'),
        bad: _color('#FFFF7B7B'),
        idle: _color('#FF5E6C80'),
        primaryBg: _color('#FFF2F5F9'),
        primaryFg: _color('#FF0A0F16'),
        primaryHover: _color('#FFFFFFFF'),
        ghostBg: _color('#FF131B26'),
        ghostHover: _color('#FF1B2634'),
        hover: _color('#FF1A2431'),
        fieldBg: _color('#FF141C27'),
        fieldBorder: _color('#FF2A3748'),
        popupBg: _color('#FF131B26'),
        chipBg: _color('#FF121A24'),
        surface3: _color('#FF1A2431'),
        topButtonHover: _color('#FF1A2431'),
        scrollThumb: _color('#FF35465A'),
        backdropTint: _color('#AD080C12'),
      );

  factory LauncherColors.light() => LauncherColors(
        bg: _color('#FFF4F6F9'),
        bgDeep: _color('#FFEEF1F6'),
        bgNav: _color('#E6F4F6F9'),
        bgTop: _color('#F2FFFFFF'),
        bgFoot: _color('#F2FFFFFF'),
        bgContent: _color('#FFF4F6F9'),
        cardBg: _color('#FFFFFFFF'),
        cardBorder: _color('#FFD8E0EA'),
        line: _color('#FFE4E9F0'),
        lineSoft: _color('#FFEDF1F6'),
        text: _color('#FF121722'),
        text2: _color('#FF465164'),
        muted: _color('#FF5E6A7C'),
        dim: _color('#FF6F7B8D'),
        accent: _color('#FF3B6EF6'),
        accentDim: _color('#FFEDF2FF'),
        accentSoft: _color('#FFEDF2FF'),
        ok: _color('#FF12B76A'),
        warn: _color('#FFF79009'),
        bad: _color('#FFF04438'),
        idle: _color('#FFB3BCCB'),
        primaryBg: _color('#FF111827'),
        primaryFg: _color('#FFFFFFFF'),
        primaryHover: _color('#FF1F2937'),
        ghostBg: _color('#FFFFFFFF'),
        ghostHover: _color('#FFF1F4F8'),
        hover: _color('#FFF1F4F8'),
        fieldBg: _color('#FFF7F9FC'),
        fieldBorder: _color('#FFC9D3E0'),
        popupBg: _color('#FFFFFFFF'),
        chipBg: _color('#FFFFFFFF'),
        surface3: _color('#FFF1F4F8'),
        topButtonHover: _color('#FFF1F4F8'),
        scrollThumb: _color('#FFCBD3DF'),
        backdropTint: _color('#F0F4F6F9'),
      );

  LauncherColors copyWith({
    Color? bad,
    Color? muted,
    Color? line,
    Color? fieldBorder,
    Color? cardBorder,
    Color? accent,
    Color? primaryBg,
    Color? primaryFg,
    Color? primaryHover,
    Color? accentDim,
    Color? accentSoft,
    Color? text,
    Color? text2,
    Color? backdropTint,
    Color? cardBg,
    Color? ghostBg,
    Color? fieldBg,
    Color? popupBg,
    Color? surface3,
  }) {
    return LauncherColors(
      bg: bg,
      bgDeep: bgDeep,
      bgNav: bgNav,
      bgTop: bgTop,
      bgFoot: bgFoot,
      bgContent: bgContent,
      cardBg: cardBg ?? this.cardBg,
      cardBorder: cardBorder ?? this.cardBorder,
      line: line ?? this.line,
      lineSoft: lineSoft,
      text: text ?? this.text,
      text2: text2 ?? this.text2,
      muted: muted ?? this.muted,
      dim: dim,
      accent: accent ?? this.accent,
      accentDim: accentDim ?? this.accentDim,
      accentSoft: accentSoft ?? this.accentSoft,
      ok: ok,
      warn: warn,
      bad: bad ?? this.bad,
      idle: idle,
      primaryBg: primaryBg ?? this.primaryBg,
      primaryFg: primaryFg ?? this.primaryFg,
      primaryHover: primaryHover ?? this.primaryHover,
      ghostBg: ghostBg ?? this.ghostBg,
      ghostHover: ghostHover,
      hover: hover,
      fieldBg: fieldBg ?? this.fieldBg,
      fieldBorder: fieldBorder ?? this.fieldBorder,
      popupBg: popupBg ?? this.popupBg,
      chipBg: chipBg,
      surface3: surface3 ?? this.surface3,
      topButtonHover: topButtonHover,
      scrollThumb: scrollThumb,
      backdropTint: backdropTint ?? this.backdropTint,
    );
  }
}

class LauncherRadii {
  const LauncherRadii({
    this.chip = LauncherTokens.radiusChip,
    this.card = LauncherTokens.radiusCard,
    this.button = LauncherTokens.radiusButton,
    this.topButton = LauncherTokens.radiusTopButton,
    this.field = LauncherTokens.radiusField,
    this.nav = LauncherTokens.radiusNav,
    this.comboItem = LauncherTokens.radiusComboItem,
    this.dialog = LauncherTokens.radiusDialog,
  });

  final double chip;
  final double card;
  final double button;
  final double topButton;
  final double field;
  final double nav;
  final double comboItem;
  final double dialog;
}

Color launcherColorFromHex(String? value,
    {Color fallback = const Color(0x00000000)}) {
  final text = (value ?? '').trim();
  if (text.isEmpty) return fallback;
  final normalized = text.startsWith('#') ? text.substring(1) : text;
  if (normalized.length != 6 && normalized.length != 8) return fallback;
  final parsed = int.tryParse(normalized, radix: 16);
  if (parsed == null) return fallback;
  return Color(normalized.length == 6 ? 0xFF000000 | parsed : parsed);
}

Color _color(String value) => launcherColorFromHex(value);
