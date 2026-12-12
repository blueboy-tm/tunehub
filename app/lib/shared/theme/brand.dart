import 'package:flutter/material.dart';

abstract final class Brand {
  static const name = 'TuneHub';
  static const seed = Color(0xffb74431);
  static const paper = Color(0xfffaf7f1);

  static ThemeData theme(Brightness brightness) {
    final colors = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
    );
    return ThemeData(
      colorScheme: colors,
      scaffoldBackgroundColor: brightness == Brightness.light
          ? paper
          : colors.surface,
      useMaterial3: true,
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colors.surfaceContainerLow,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(18)),
      ),
    );
  }
}
