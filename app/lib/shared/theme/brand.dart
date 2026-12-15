import 'package:flutter/material.dart';

/// Approved Wave palette and semantic layout tokens (Goal 6.2).
abstract final class Brand {
  static const name = 'TuneHub';
  static const night = Color(0xff101426);
  static const cyan = Color(0xff13ccff);
  static const blue = Color(0xff2860ef);
  static const violet = Color(0xff7336db);
  static const magenta = Color(0xffe736a6);
  static const seed = violet;
  static const paper = Color(0xfff7f8fc);

  static ThemeData theme(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final canvas = dark ? night : paper;
    final surface = dark ? const Color(0xff1a2038) : Colors.white;
    final raised = dark ? const Color(0xff232a44) : const Color(0xffeef0f8);
    final text = dark ? const Color(0xfff4f4fd) : const Color(0xff15172a);
    final muted = dark ? const Color(0xffa8aec4) : const Color(0xff4f5872);
    final primary = dark ? violet : const Color(0xff6034b6);
    final accent = dark ? const Color(0xffb18aff) : const Color(0xff6034b6);
    final focus = dark ? const Color(0xff79dfff) : const Color(0xff1559b8);
    final divider = dark ? const Color(0xff3a415d) : const Color(0xffd5d9e7);
    // Decorative dividers are subtle; interactive outlines must be stronger.
    final outline = dark ? const Color(0xff8993b0) : const Color(0xff68738d);
    final error = dark ? const Color(0xffff9ca9) : const Color(0xffb3263b);
    final colors = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
    ).copyWith(
      primary: accent,
      onPrimary: dark ? night : Colors.white,
      primaryContainer: raised,
      onPrimaryContainer: accent,
      secondary: accent,
      onSecondary: dark ? night : Colors.white,
      secondaryContainer: raised,
      onSecondaryContainer: accent,
      surface: surface,
      onSurface: text,
      onSurfaceVariant: muted,
      surfaceContainerLowest: canvas,
      surfaceContainerLow: canvas,
      surfaceContainer: surface,
      surfaceContainerHigh: raised,
      surfaceContainerHighest: raised,
      outline: outline,
      outlineVariant: divider,
      error: error,
      onError: dark ? night : Colors.white,
      surfaceTint: Colors.transparent,
    );
    final tokens = BrandStatusColors(
      success: dark ? const Color(0xff5fdc9b) : const Color(0xff167344),
      warning: dark ? const Color(0xfff5c378) : const Color(0xff875000),
      focus: focus,
    );
    final base = ThemeData(
      colorScheme: colors,
      useMaterial3: true,
      scaffoldBackgroundColor: canvas,
      visualDensity: VisualDensity.standard,
      materialTapTargetSize: MaterialTapTargetSize.padded,
      extensions: [tokens],
    );
    final rounded = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(BrandRadius.card),
    );
    OutlineInputBorder inputBorder(Color color, {double width = 1}) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(BrandRadius.card),
          borderSide: BorderSide(color: color, width: width),
        );
    return base.copyWith(
      textTheme: base.textTheme.copyWith(
        headlineLarge: base.textTheme.headlineLarge?.copyWith(fontSize: 32, fontWeight: FontWeight.w700),
        headlineMedium: base.textTheme.headlineMedium?.copyWith(fontSize: 28, fontWeight: FontWeight.w700),
        titleLarge: base.textTheme.titleLarge?.copyWith(fontSize: 22, fontWeight: FontWeight.w600),
        titleMedium: base.textTheme.titleMedium?.copyWith(fontSize: 16, fontWeight: FontWeight.w600),
        bodyMedium: base.textTheme.bodyMedium?.copyWith(fontSize: 14),
      ),
      appBarTheme: AppBarThemeData(
        backgroundColor: canvas,
        foregroundColor: text,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
      ),
      cardTheme: CardThemeData(
        color: surface,
        elevation: 0,
        shape: rounded,
        margin: EdgeInsets.zero,
      ),
      dividerTheme: DividerThemeData(color: divider, thickness: 1, space: 1),
      inputDecorationTheme: InputDecorationThemeData(
        filled: true,
        fillColor: surface,
        border: inputBorder(outline),
        enabledBorder: inputBorder(outline),
        focusedBorder: inputBorder(focus, width: 2),
        errorBorder: inputBorder(error),
        focusedErrorBorder: inputBorder(error, width: 2),
        contentPadding: const EdgeInsets.symmetric(horizontal: BrandSpace.lg, vertical: BrandSpace.md),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: primary,
          foregroundColor: Colors.white,
          minimumSize: const Size(48, 48),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(BrandRadius.control)),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(48, 48),
          side: BorderSide(color: outline),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(BrandRadius.control)),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: ButtonStyle(
          minimumSize: const WidgetStatePropertyAll(Size(48, 48)),
          overlayColor: WidgetStateProperty.resolveWith((states) =>
              states.contains(WidgetState.focused) ? focus.withValues(alpha: .18) : null),
        ),
      ),
      chipTheme: base.chipTheme.copyWith(
        backgroundColor: surface,
        selectedColor: raised,
        side: BorderSide(color: outline),
        shape: const StadiumBorder(),
        labelStyle: TextStyle(color: text),
      ),
      listTileTheme: ListTileThemeData(
        shape: rounded,
        contentPadding: const EdgeInsets.symmetric(horizontal: BrandSpace.md),
        minVerticalPadding: BrandSpace.sm,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: surface,
        indicatorColor: raised,
        elevation: 0,
        labelBehavior: NavigationDestinationLabelBehavior.onlyShowSelected,
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: surface,
        indicatorColor: raised,
        selectedIconTheme: IconThemeData(color: accent),
        selectedLabelTextStyle: TextStyle(color: accent, fontWeight: FontWeight.w600),
        unselectedIconTheme: IconThemeData(color: muted),
        unselectedLabelTextStyle: TextStyle(color: muted),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: raised,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(BrandRadius.panel)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: raised,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(BrandRadius.panel)),
      ),
      popupMenuTheme: PopupMenuThemeData(color: raised, shape: rounded),
    );
  }
}

abstract final class BrandSpace {
  static const double xs = 4, sm = 8, md = 12, lg = 16, xl = 24, xxl = 32, hero = 48;
}

abstract final class BrandRadius {
  static const double control = 8, card = 12, panel = 16, hero = 24;
}

@immutable
class BrandStatusColors extends ThemeExtension<BrandStatusColors> {
  const BrandStatusColors({required this.success, required this.warning, required this.focus});
  final Color success;
  final Color warning;
  final Color focus;

  @override
  BrandStatusColors copyWith({Color? success, Color? warning, Color? focus}) =>
      BrandStatusColors(success: success ?? this.success, warning: warning ?? this.warning, focus: focus ?? this.focus);

  @override
  BrandStatusColors lerp(covariant BrandStatusColors? other, double t) {
    if (other == null) return this;
    return BrandStatusColors(
      success: Color.lerp(success, other.success, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      focus: Color.lerp(focus, other.focus, t)!,
    );
  }
}
