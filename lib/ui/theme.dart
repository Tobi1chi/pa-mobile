// Design tokens from docs/design/canvas/New*.dc.html (pa-ui visual language:
// soft paper/lavender background, near-black primary, indigo accent, amber
// "等你").

import 'package:material_ui/material_ui.dart';

abstract final class Pa {
  static const ink = Color(0xFF15161E);
  static const ink2 = Color(0xFF2A2B36);
  static const muted = Color(0xFF6E6F7E);
  static const faint = Color(0xFF8A8B99);
  static const time = Color(0xFF7B7C8C);
  static const placeholder = Color(0xFFA3A4B3);
  static const chevron = Color(0xFFB0B1BD);
  static const bg = Color(0xFFF6F6FA);
  static const bgTop = Color(0xFFECEAFF);
  static const bgMid = Color(0xFFF4F3FA);
  static const sheet = Color(0xFFF7F7FA);
  static const card = Color(0xFFFFFFFF);
  static const fill = Color(0xFFF0F0F5);
  static const fill2 = Color(0xFFEAEAF0);
  static const divider = Color(0xFFF0F0F4);
  static const handle = Color(0xFFCFCED8);
  static const scrim = Color(0xFF8E8C9E);

  static const accent = Color(0xFF4655D4);
  static const indigo = Color(0xFF3E4BD0);
  static const indigoSoft = Color(0xFFE8EAFF);
  static const chipBorder = Color(0xFFDCDAF5);
  static const dot = Color(0xFF5A55E8);

  static const amber = Color(0xFF8A4B00);
  static const amberSoft = Color(0xFFFFE9CC);
  static const amberBorder = Color(0xFFF6E3C6);
  static const amberMuted = Color(0xFFA6814E);
  static const amberDash = Color(0xFFE2D2B8);
  static const amberMutedSoft = Color(0xFFF4EBDD);
  static const highlight = Color(0xFFFFF3D6);

  static const green = Color(0xFF34C759);
  static const greenText = Color(0xFF1B7A43);
  static const offlineGrey = Color(0xFFB0B1BD);
  static const offlineBubble = Color(0xFF5C5D68);
  static const danger = Color(0xFFC23A2B);

  static const r22 = BorderRadius.all(Radius.circular(22));
  static const r20 = BorderRadius.all(Radius.circular(20));

  static const softShadow = [
    BoxShadow(color: Color(0x0A141428), blurRadius: 2, offset: Offset(0, 1)),
    BoxShadow(color: Color(0x14282850), blurRadius: 24, offset: Offset(0, 10)),
  ];
  static const cardShadow = [
    BoxShadow(color: Color(0x0A141428), blurRadius: 2, offset: Offset(0, 1)),
    BoxShadow(color: Color(0x0F28285A), blurRadius: 20, offset: Offset(0, 8)),
  ];
  static const pinShadow = [
    BoxShadow(color: Color(0x0A141428), blurRadius: 2, offset: Offset(0, 1)),
    BoxShadow(color: Color(0x1A28285A), blurRadius: 28, offset: Offset(0, 12)),
  ];

  static const pageGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [bgTop, bgMid, bg],
    stops: [0, .26, 1],
  );
  static const offlineGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0xFFE9E9EE), Color(0xFFF4F4F7), bg],
    stops: [0, .26, 1],
  );
  static const pairGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0xFFE8E5FF), Color(0xFFF3F1FB), Color(0xFFFBF7F3)],
    stops: [0, .4, 1],
  );
}

ThemeData buildTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: Pa.accent,
    primary: Pa.ink,
    onPrimary: Colors.white,
    secondary: Pa.indigo,
    surface: Pa.bg,
    onSurface: Pa.ink,
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: Pa.bg,
    fontFamilyFallback: const ['PingFang SC', 'Noto Sans SC', 'Noto Sans CJK SC'],
    textTheme: const TextTheme(
      bodyMedium: TextStyle(fontSize: 15, height: 22 / 15, color: Pa.ink),
      bodyLarge: TextStyle(fontSize: 16, height: 24 / 16, color: Pa.ink),
    ),
    splashFactory: InkSparkle.splashFactory,
    snackBarTheme: const SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: Pa.ink,
      shape: StadiumBorder(),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Pa.sheet,
      modalBarrierColor: Color(0x6B141423),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(30))),
      showDragHandle: false,
    ),
    switchTheme: SwitchThemeData(
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Pa.ink : const Color(0xFFE2E2EA)),
      thumbColor: const WidgetStatePropertyAll(Colors.white),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
  );
}
