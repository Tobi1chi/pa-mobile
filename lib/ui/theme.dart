// Design tokens — pa-mobile 改动清单 §2 (2026-12-10, 「按旅程重画」).
//
// [Pa] holds the light palette as constants (cheap, const-friendly);
// [PaTokens] is the ThemeExtension the widgets read, with a dark variant and
// the five accent themes from 外观 (0 靛蓝 · 1 莓粉 · 2 青绿 · 3 橘 · 4 石墨).

import 'package:material_ui/material_ui.dart';

import 'pa_skin.dart';

abstract final class Pa {
  // Text
  static const ink = Color(0xFF15161E); // body, primary buttons, my bubble
  static const ink2 = Color(0xFF2A2B36); // long-form body (mail text)
  static const text2 = Color(0xFF4A4B5A); // secondary
  static const muted = Color(0xFF6E6F7E); // tertiary: captions, times (5.0:1 on white)
  static const faint = muted; // legacy alias — #8A8B99 failed contrast
  static const time = muted; // legacy alias — #7B7C8C failed contrast
  static const placeholder = Color(0xFFA3A4B3); // inputs, struck-through done items only
  static const chevron = Color(0xFFB0B1BD);
  static const title2 = Color(0xFF7E7BA3); // second line of the big title

  // Surfaces
  static const bg = Color(0xFFF6F6FA);
  static const sheet = Color(0xFFF7F7FA);
  static const card = Color(0xFFFFFFFF);
  static const fill = Color(0xFFF0F0F5); // secondary buttons, segmented, grey tags
  static const fill2 = fill; // #ECECF2 merged into fill
  static const divider = Color(0xFFF0F0F4);
  static const handle = Color(0xFFCFCED8);
  static const scrim = Color(0xFF8E8C9E);
  static const hairline = Color(0xFFE6E6EE); // outlined composer buttons

  // Accents
  static const indigo = Color(0xFF3E4BD0); // quick replies, links
  static const accent = indigo;
  static const indigoSoft = Color(0xFFE8EAFF);
  static const chipBorder = Color(0xFFDCDAF5);
  static const brand = Color(0xFF5A55E8); // "她在干嘛" dots
  static const dot = brand;
  static const green = Color(0xFF34C759); // online dot, answer key only
  static const greenSoft = Color(0xFFE2F5E9);
  static const greenText = Color(0xFF1B7A43);
  static const danger = Color(0xFFC23A2B);
  static const dangerSoft = Color(0xFFFDE7E4);
  static const pink = Color(0xFFB0457A);
  static const pinkSoft = Color(0xFFFCE8F1);

  // Waiting ("等你")
  static const amber = Color(0xFF8A4B00);
  static const amberBright = Color(0xFFF2A43A);
  static const amberSoft = Color(0xFFFFE9CC);
  static const amberBorder = Color(0xFFF6E3C6);
  static const amberMuted = Color(0xFFA6814E);
  static const amberDash = Color(0xFFE2D2B8);
  static const amberMutedSoft = Color(0xFFF4EBDD);
  static const warmBrown = Color(0xFFB07A2E);
  static const highlight = Color(0xFFFFF3D6);

  static const offlineGrey = Color(0xFFB0B1BD);
  static const offlineBubble = Color(0xFF5C5D68);

  // Radii
  static const r22 = BorderRadius.all(Radius.circular(22)); // cards
  static const r20 = BorderRadius.all(Radius.circular(20));
  static const r28 = BorderRadius.all(Radius.circular(28)); // hero, composer

  // Shadows (§2 圆角和投影)
  static const cardShadow = [
    BoxShadow(color: Color(0x0A141428), blurRadius: 2, offset: Offset(0, 1)),
    BoxShadow(color: Color(0x0F28285A), blurRadius: 20, offset: Offset(0, 8)),
  ];
  static const softShadow = cardShadow;
  static const inputShadow = [
    BoxShadow(color: Color(0x0A141428), blurRadius: 2, offset: Offset(0, 1)),
    BoxShadow(color: Color(0x1F28285A), blurRadius: 40, offset: Offset(0, 16)),
  ];
  static const pinShadow = inputShadow;
  static const buttonShadow = [BoxShadow(color: Color(0x4015161E), blurRadius: 14, offset: Offset(0, 6))];
  static const headerButtonShadow = [
    BoxShadow(color: Color(0x0D141428), blurRadius: 2, offset: Offset(0, 1)),
    BoxShadow(color: Color(0x1428285A), blurRadius: 16, offset: Offset(0, 6)),
  ];

  static const pairGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0xFFE4E2FF), Color(0xFFEEECFF), bg],
    stops: [0, .22, .48],
  );
}

/// The six reach levels (§1). [index] is the tier number; gentle is the
/// pink "主动来点" call.
enum Tier {
  silent(0, '静默完成', Color(0xFF4A4B5A), Color(0xFFF0F0F5)),
  digest(1, '定时汇报', Color(0xFF1B7A43), Color(0xFFE2F5E9)),
  notify(2, '通知', Color(0xFF3E4BD0), Color(0xFFE8EAFF)),
  remind(3, '提醒', Color(0xFF8A4B00), Color(0xFFFFE9CC)),
  urgent(4, '紧急', Color(0xFFC23A2B), Color(0xFFFDE7E4)),
  gentle(-1, '主动来点', Color(0xFFB0457A), Color(0xFFFCE8F1));

  const Tier(this.level, this.label, this.fg, this.bg);
  final int level;
  final String label;
  final Color fg;
  final Color bg;

  static Tier of(int level) => switch (level) {
        >= 4 => urgent,
        3 => remind,
        2 => notify,
        1 => digest,
        _ => silent,
      };
}

/// Page background variants (§2 背景).
enum Backdrop { primary, offline, missed, plain }

@immutable
class PaTokens extends ThemeExtension<PaTokens> {
  const PaTokens({
    this.skin,
    required this.brightness,
    required this.accentIndex,
    required this.ink,
    required this.ink2,
    required this.text2,
    required this.muted,
    required this.placeholder,
    required this.title2,
    required this.bg,
    required this.bgWash,
    required this.bgWash2,
    required this.glowA,
    required this.glowB,
    required this.sheet,
    required this.card,
    required this.fill,
    required this.divider,
    required this.hairline,
    required this.accent,
    required this.accentSoft,
    required this.chipBorder,
    required this.brand,
    required this.myBubble,
    required this.myBubbleFg,
    required this.offlineBubble,
    required this.amber,
    required this.amberBright,
    required this.amberSoft,
    required this.amberBorder,
    required this.green,
    required this.greenSoft,
    required this.greenText,
    required this.danger,
    required this.cardShadow,
    required this.inputShadow,
  });

  final PaSkin? skin;
  final Brightness brightness;
  final int accentIndex;
  final Color ink;
  final Color ink2;
  final Color text2;
  final Color muted;
  final Color placeholder;
  final Color title2;
  final Color bg;
  final Color bgWash;
  final Color bgWash2;
  final Color glowA;
  final Color glowB;
  final Color sheet;
  final Color card;
  final Color fill;
  final Color divider;
  final Color hairline;
  final Color accent;
  final Color accentSoft;
  final Color chipBorder;
  final Color brand;
  final Color myBubble;
  final Color myBubbleFg;
  final Color offlineBubble;
  final Color amber;
  final Color amberBright;
  final Color amberSoft;
  final Color amberBorder;
  final Color green;
  final Color greenSoft;
  final Color greenText;
  final Color danger;
  final List<BoxShadow> cardShadow;
  final List<BoxShadow> inputShadow;

  // Legacy names kept for screens that still read them.
  Color get faint => muted;
  List<BoxShadow> get softShadow => cardShadow;
  List<BoxShadow> get pinShadow => inputShadow;
  Color get onInk {
    final normal = isDark ? const Color(0xFF111218) : Colors.white;
    return skin == null ? normal : legibleOn(ink, normal);
  }

  bool get isDark => brightness == Brightness.dark;

  /// 一级页: purple wash fading into the page colour at 48%.
  LinearGradient get pageGradient => LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [bgWash, bgWash2, bg, bg],
        stops: const [0, .22, .48, 1],
      );

  LinearGradient get offlineGradient => LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: isDark
            ? const [Color(0xFF1F2028), Color(0xFF181920), Color(0xFF111218), Color(0xFF111218)]
            : const [Color(0xFFE3E3EA), Color(0xFFECECF1), Pa.bg, Pa.bg],
        stops: const [0, .22, .48, 1],
      );

  LinearGradient get missedGradient => LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: isDark
            ? const [Color(0xFF2B1B27), Color(0xFF221B2E), Color(0xFF111218), Color(0xFF111218)]
            : const [Color(0xFFF6E3F1), Color(0xFFF3EAFB), Pa.bg, Pa.bg],
        stops: const [0, .22, .48, 1],
      );

  static PaTokens of(BuildContext context) => Theme.of(context).extension<PaTokens>() ?? _lightDefault;
  static final _lightDefault = PaTokens.light();

  // (wash top, wash 22%, accent, accent soft, glow A) per accent theme.
  static (Color, Color, Color, Color, Color) _light(int i) => switch (i) {
        1 => (const Color(0xFFF8E2EE), const Color(0xFFFBECF4), const Color(0xFFB0457A), const Color(0xFFFCE8F1),
            const Color(0x73FFAACD)),
        2 => (const Color(0xFFDDF2EC), const Color(0xFFEAF6F2), const Color(0xFF1F7A6C), const Color(0xFFDDF3EC),
            const Color(0x7390DCC8)),
        3 => (const Color(0xFFFCE6D4), const Color(0xFFFDF0E5), const Color(0xFFA45526), const Color(0xFFFCE7D6),
            const Color(0x73FFC8A0)),
        4 => (const Color(0xFFE6E7EE), const Color(0xFFEFEFF4), const Color(0xFF4A4B5A), const Color(0xFFE5E6ED),
            const Color(0x66B4B4C8)),
        _ => (const Color(0xFFE4E2FF), const Color(0xFFEEECFF), Pa.indigo, Pa.indigoSoft, const Color(0x73A096FF)),
      };

  static (Color, Color) _dark(int i) => switch (i) {
        1 => (const Color(0xFFE582B3), const Color(0xFF392130)),
        2 => (const Color(0xFF5EC4B4), const Color(0xFF1D332E)),
        3 => (const Color(0xFFE69D6E), const Color(0xFF38291D)),
        4 => (const Color(0xFFA6A8BA), const Color(0xFF2A2C36)),
        _ => (const Color(0xFF8A94FF), const Color(0xFF25284A)),
      };

  factory PaTokens.light({int accentIndex = 0}) {
    final (wash, wash2, accent, soft, glow) = _light(accentIndex);
    return PaTokens(
      brightness: Brightness.light,
      accentIndex: accentIndex,
      ink: Pa.ink,
      ink2: Pa.ink2,
      text2: Pa.text2,
      muted: Pa.muted,
      placeholder: Pa.placeholder,
      title2: accentIndex == 0 ? Pa.title2 : Color.lerp(accent, Pa.muted, .45)!,
      bg: Pa.bg,
      bgWash: wash,
      bgWash2: wash2,
      glowA: glow,
      glowB: const Color(0x73FFCDB4),
      sheet: Pa.sheet,
      card: Pa.card,
      fill: Pa.fill,
      divider: Pa.divider,
      hairline: Pa.hairline,
      accent: accent,
      accentSoft: soft,
      chipBorder: accentIndex == 0 ? Pa.chipBorder : Color.lerp(accent, Colors.white, .78)!,
      brand: accentIndex == 0 ? Pa.brand : accent,
      myBubble: Pa.ink,
      myBubbleFg: Colors.white,
      offlineBubble: Pa.offlineBubble,
      amber: Pa.amber,
      amberBright: Pa.amberBright,
      amberSoft: Pa.amberSoft,
      amberBorder: Pa.amberBorder,
      green: Pa.green,
      greenSoft: Pa.greenSoft,
      greenText: Pa.greenText,
      danger: Pa.danger,
      cardShadow: Pa.cardShadow,
      inputShadow: Pa.inputShadow,
    );
  }

  factory PaTokens.dark({int accentIndex = 0}) {
    final (accent, soft) = _dark(accentIndex);
    const bg = Color(0xFF111218);
    const card = Color(0xFF1B1C25);
    return PaTokens(
      brightness: Brightness.dark,
      accentIndex: accentIndex,
      ink: const Color(0xFFF3F4FA),
      ink2: const Color(0xFFD5D7E4),
      text2: const Color(0xFFB9BBCB),
      muted: const Color(0xFF9C9EB0),
      placeholder: const Color(0xFF67697B),
      title2: const Color(0xFFA5A2C8),
      bg: bg,
      bgWash: Color.lerp(soft, bg, .2)!,
      bgWash2: Color.lerp(soft, bg, .6)!,
      glowA: accent.withValues(alpha: .18),
      glowB: const Color(0x26FFB48C),
      sheet: const Color(0xFF161720),
      card: card,
      fill: const Color(0xFF252734),
      divider: const Color(0xFF282A38),
      hairline: const Color(0xFF2E3040),
      accent: accent,
      accentSoft: soft,
      chipBorder: Color.lerp(accent, card, .65)!,
      brand: accent,
      myBubble: const Color(0xFF2F345C),
      myBubbleFg: const Color(0xFFF6F7FF),
      offlineBubble: const Color(0xFF333544),
      amber: const Color(0xFFFFC57A),
      amberBright: const Color(0xFFF2A43A),
      amberSoft: const Color(0xFF382814),
      amberBorder: const Color(0xFF5A3F1B),
      green: const Color(0xFF42D66A),
      greenSoft: const Color(0xFF173322),
      greenText: const Color(0xFF7AE89A),
      danger: const Color(0xFFFF7A6B),
      cardShadow: const [BoxShadow(color: Color(0x3D000000), blurRadius: 14, offset: Offset(0, 6))],
      inputShadow: const [BoxShadow(color: Color(0x5C000000), blurRadius: 24, offset: Offset(0, 10))],
    );
  }

  /// Keep the built-in semantic colours for approvals, danger and offline status.
  /// A pack with just a background or texture leaves the palette unchanged.
  PaTokens withSkin(PaSkin pack) {
    final palette = pack.colors;
    final background = palette['bg'] ?? bg;
    final panel = palette['card'] ?? card;
    final tint = palette['accent'];
    final wash = tint ?? palette['bg'];
    Color foreground(String name, Color fallback) =>
        palette[name] == null && palette['card'] == null ? fallback : legibleOn(panel, palette[name] ?? fallback);
    final text = foreground('ink', ink);
    return PaTokens(
      skin: pack,
      brightness: brightness,
      accentIndex: accentIndex,
      ink: text,
      ink2: palette['ink'] == null ? ink2 : text,
      text2: foreground('text2', text2),
      muted: foreground('muted', muted),
      placeholder: placeholder,
      title2: tint ?? title2,
      bg: background,
      bgWash: wash == null ? bgWash : Color.lerp(background, wash, .14)!,
      bgWash2: wash == null ? bgWash2 : Color.lerp(background, wash, .06)!,
      glowA: wash?.withValues(alpha: isDark ? .18 : .16) ?? glowA,
      glowB: wash?.withValues(alpha: .08) ?? glowB,
      sheet: palette['sheet'] ?? sheet,
      card: panel,
      fill: palette['fill'] ?? fill,
      divider: palette['divider'] ?? divider,
      hairline: palette['divider'] ?? hairline,
      accent: tint ?? accent,
      accentSoft: tint == null ? accentSoft : Color.lerp(panel, tint, .12)!,
      chipBorder: tint == null ? chipBorder : Color.lerp(panel, tint, .28)!,
      brand: tint ?? brand,
      myBubble: myBubble,
      myBubbleFg: myBubbleFg,
      offlineBubble: offlineBubble,
      amber: amber,
      amberBright: amberBright,
      amberSoft: amberSoft,
      amberBorder: amberBorder,
      green: green,
      greenSoft: greenSoft,
      greenText: greenText,
      danger: danger,
      cardShadow: cardShadow,
      inputShadow: inputShadow,
    );
  }

  // Tokens are swapped whole (theme / accent change), never field by field.
  @override
  PaTokens copyWith() => this;

  @override
  PaTokens lerp(ThemeExtension<PaTokens>? other, double t) => other is PaTokens && t >= .5 ? other : this;
}

/// Type scale (§2 文字). Sizes are logical px and scale with the system font
/// size; layouts must let cards grow rather than clip.
abstract final class PaText {
  static const title = TextStyle(fontSize: 30, height: 38 / 30, fontWeight: FontWeight.w600, letterSpacing: -.4);
  static const callTitle = TextStyle(fontSize: 22, height: 28 / 22, fontWeight: FontWeight.w600);
  static const heroTitle = TextStyle(fontSize: 19, height: 25 / 19, fontWeight: FontWeight.w600);
  static const name = TextStyle(fontSize: 17, height: 22 / 17, fontWeight: FontWeight.w600);
  static const input = TextStyle(fontSize: 16, height: 1.5);
  static const body = TextStyle(fontSize: 15, height: 22 / 15);
  static const button = TextStyle(fontSize: 14, height: 20 / 14, fontWeight: FontWeight.w500);
  static const caption = TextStyle(fontSize: 13, height: 18 / 13);
  static const label = TextStyle(fontSize: 12, height: 16 / 12);
}

const paFontFallback = ['PingFang SC', 'Noto Sans SC', 'Noto Sans CJK SC', 'Source Han Sans SC'];

Color legibleOn(Color background, Color preferred) {
  final a = background.computeLuminance() + .05;
  final b = preferred.computeLuminance() + .05;
  if ((a > b ? a / b : b / a) >= 4.5) return preferred;
  return a >= .23 ? Colors.black : Colors.white;
}

ThemeData buildTheme({Brightness brightness = Brightness.light, int accentIndex = 0, PaSkin? skin}) {
  final base = brightness == Brightness.dark
      ? PaTokens.dark(accentIndex: accentIndex)
      : PaTokens.light(accentIndex: accentIndex);
  final tokens = skin == null ? base : base.withSkin(skin);
  final scheme = ColorScheme.fromSeed(
    seedColor: tokens.accent,
    brightness: brightness,
    primary: tokens.ink,
    onPrimary: tokens.onInk,
    secondary: tokens.accent,
    surface: tokens.bg,
    onSurface: tokens.ink,
  );
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: tokens.bg,
    fontFamily: skin?.fontFamily ?? 'Inter',
    fontFamilyFallback: skin?.fontFamily == null ? paFontFallback : const ['Inter', ...paFontFallback],
    extensions: [tokens],
    textTheme: TextTheme(
      bodyMedium: PaText.body.copyWith(color: tokens.ink),
      bodyLarge: PaText.input.copyWith(color: tokens.ink),
      bodySmall: PaText.caption.copyWith(color: tokens.muted),
    ),
    // Ripples cost a shader compile on first tap; the designs use press scale.
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: tokens.accent,
      selectionColor: tokens.accent.withValues(alpha: .22),
      selectionHandleColor: tokens.accent,
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: tokens.isDark ? tokens.card : tokens.ink,
      contentTextStyle: TextStyle(color: tokens.isDark ? tokens.ink : Colors.white, fontSize: 14),
      shape: const StadiumBorder(),
      elevation: 0,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: tokens.sheet,
      modalBarrierColor: const Color(0x6B141423),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(30))),
      showDragHandle: false,
      elevation: 0,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: tokens.card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
    ),
    switchTheme: SwitchThemeData(
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? tokens.ink : tokens.fill),
      thumbColor: const WidgetStatePropertyAll(Colors.white),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
  );
}
