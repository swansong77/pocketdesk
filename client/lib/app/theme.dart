import 'package:flutter/material.dart';

class PocketDeskTheme {
  static const Color bg = Color(0xFF0A0C10);
  static const Color surface = Color(0xCC141821);
  static const Color surfaceSolid = Color(0xFF141821);
  static const Color border = Color(0x26FFFFFF);
  static const Color accent = Color(0xFF4F9CFF);
  static const Color online = Color(0xFF34D399);
  static const Color warning = Color(0xFFFBBF24);
  static const Color offline = Color(0xFF6B7280);

  static ThemeData dark() {
    return ThemeData(
      brightness: Brightness.dark,
      scaffoldBackgroundColor: bg,
      colorScheme: const ColorScheme.dark(
        primary: accent,
        surface: surfaceSolid,
      ),
      useMaterial3: true,
      cardTheme: CardThemeData(
        color: surfaceSolid,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: border),
        ),
      ),
    );
  }
}
