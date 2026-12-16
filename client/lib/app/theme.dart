import 'package:flutter/material.dart';

class PocketDeskTheme {
  static const Color bg = Color(0xFF06070B);
  static const Color bgElevated = Color(0xFF0E1118);
  static const Color surface = Color(0xD9121621);
  static const Color surfaceSolid = Color(0xFF131722);
  static const Color surfaceHighlight = Color(0xFF1A2030);
  static const Color border = Color(0x1EFFFFFF);
  static const Color borderStrong = Color(0x36FFFFFF);
  static const Color accent = Color(0xFF3DD6F5);
  static const Color accentDeep = Color(0xFF0A242E);
  static const Color online = Color(0xFF35D07F);
  static const Color warning = Color(0xFFFBBF24);
  static const Color offline = Color(0xFF7B8499);
  static const Color danger = Color(0xFFF87171);

  static ThemeData dark() {
    return ThemeData(
      brightness: Brightness.dark,
      scaffoldBackgroundColor: bg,
      colorScheme: const ColorScheme.dark(
        primary: accent,
        onPrimary: Color(0xFF041016),
        secondary: Color(0xFF64E8FF),
        onSecondary: Color(0xFF041016),
        surface: surfaceSolid,
        onSurface: Color(0xFFF3F6FC),
        outline: border,
      ),
      useMaterial3: true,
      appBarTheme: const AppBarTheme(
        backgroundColor: bg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
      ),
      cardTheme: CardThemeData(
        color: surfaceSolid,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: border),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: accent,
          foregroundColor: const Color(0xFF041016),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: const Color(0xFFE2E8F0),
          side: const BorderSide(color: borderStrong),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: accent,
        foregroundColor: const Color(0xFF041016),
        elevation: 4,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: accent,
        inactiveTrackColor: Colors.white12,
        thumbColor: Colors.white,
        overlayColor: accent.withValues(alpha: 0.2),
        trackHeight: 4,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surfaceHighlight,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: const BorderSide(color: border),
        ),
      ),
    );
  }
}
