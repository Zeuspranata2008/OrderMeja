import 'package:flutter/material.dart';

/// Tema Material 3 untuk dua flavor OrderMeja.
class AppTheme {
  AppTheme._();

  /// Warna utama flavor Kasir.
  static const Color kasirColor = Color(0xFF1E3A5F);

  /// Warna utama flavor Pelanggan.
  static const Color pelangganColor = Color(0xFFF26419);

  static ThemeData get kasir => _build(kasirColor);

  static ThemeData get pelanggan => _build(pelangganColor);

  static ThemeData _build(Color seed) {
    final ColorScheme scheme = ColorScheme.fromSeed(seedColor: seed).copyWith(
      primary: seed,
      onPrimary: Colors.white,
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: scheme.surface,
      appBarTheme: AppBarTheme(
        backgroundColor: seed,
        foregroundColor: Colors.white,
        centerTitle: true,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: seed,
          foregroundColor: Colors.white,
          minimumSize: const Size.fromHeight(48),
        ),
      ),
    );
  }
}
