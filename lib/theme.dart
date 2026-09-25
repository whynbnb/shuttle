import 'package:flutter/material.dart';

class ShuttleColors {
  static const seed = Color(0xFF4F8CFF);
  static const accent = Color(0xFF19E3B1);
  static const send = Color(0xFF4F8CFF);
  static const receive = Color(0xFF19E3B1);
  static const danger = Color(0xFFFF5C7A);
  static const warn = Color(0xFFFFB454);

  static const gradient = LinearGradient(
    colors: [Color(0xFF4F8CFF), Color(0xFF19E3B1)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );
}

ThemeData buildShuttleTheme(Brightness brightness) {
  final isDark = brightness == Brightness.dark;
  final scheme = ColorScheme.fromSeed(
    seedColor: ShuttleColors.seed,
    brightness: brightness,
    primary: ShuttleColors.seed,
    secondary: ShuttleColors.accent,
    surface: isDark ? const Color(0xFF12161D) : Colors.white,
  );

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: isDark ? const Color(0xFF0B0E13) : const Color(0xFFF4F6FB),
    fontFamily: 'Helvetica Neue',
    cardTheme: CardThemeData(
      elevation: 0,
      color: scheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: isDark ? const Color(0xFF1A2029) : const Color(0xFFEEF1F7),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
  );
}
