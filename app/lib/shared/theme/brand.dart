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

  /// Quiet tonal finish; no per-row blur, shaders or animated decoration.
  static LinearGradient panelGradient(ThemeData theme) => LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [theme.colorScheme.surfaceContainerHigh, theme.colorScheme.surface],
  );

  static RadialGradient heroGradient(ThemeData theme, TextDirection direction) {
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final surface = colors.surface;
    return RadialGradient(
      center: AlignmentDirectional.topEnd.resolve(direction),
      radius: 1.45,
      colors: [
        Color.alphaBlend(violet.withValues(alpha: dark ? .32 : .13), surface),
        Color.alphaBlend(blue.withValues(alpha: dark ? .14 : .06), surface),
        surface,
      ],
      stops: const [0, .5, 1],
    );
  }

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
    final selectedSurface = Color.alphaBlend(accent.withValues(alpha: dark ? .13 : .09), surface);
    final selectionShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(BrandRadius.control),
    );
    OutlineInputBorder inputBorder(Color color, {double width = 1}) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(BrandRadius.control),
          borderSide: BorderSide(color: color, width: width),
        );
    return base.copyWith(
      textTheme: base.textTheme.copyWith(
        headlineLarge: base.textTheme.headlineLarge?.copyWith(fontSize: 34, fontWeight: FontWeight.w700, height: 1.15),
        headlineMedium: base.textTheme.headlineMedium?.copyWith(fontSize: 28, fontWeight: FontWeight.w700, height: 1.2),
        titleLarge: base.textTheme.titleLarge?.copyWith(fontSize: 24, fontWeight: FontWeight.w600, height: 1.25),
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
        shape: rounded.copyWith(side: BorderSide(color: divider.withValues(alpha: .65))),
        margin: EdgeInsets.zero,
      ),
      dividerTheme: DividerThemeData(color: divider, thickness: 1, space: 1),
      inputDecorationTheme: InputDecorationThemeData(
        filled: true,
        fillColor: WidgetStateColor.resolveWith((states) =>
            states.contains(WidgetState.disabled) ? canvas : raised),
        prefixIconColor: muted,
        suffixIconColor: muted,
        labelStyle: TextStyle(color: muted),
        floatingLabelStyle: WidgetStateTextStyle.resolveWith((states) =>
            TextStyle(color: states.contains(WidgetState.error) ? error :
                states.contains(WidgetState.focused) ? focus : muted)),
        hintStyle: TextStyle(color: muted),
        border: inputBorder(outline),
        enabledBorder: inputBorder(outline),
        disabledBorder: inputBorder(divider),
        focusedBorder: inputBorder(focus, width: 2),
        errorBorder: inputBorder(error),
        focusedErrorBorder: inputBorder(error, width: 2),
        contentPadding: const EdgeInsets.symmetric(horizontal: BrandSpace.lg, vertical: BrandSpace.lg),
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
        selectedColor: selectedSurface,
        checkmarkColor: accent,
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
        indicatorColor: selectedSurface,
        indicatorShape: selectionShape,
        iconTheme: WidgetStateProperty.resolveWith((states) => IconThemeData(
          size: 24,
          color: states.contains(WidgetState.selected) ? accent : muted,
        )),
        elevation: 0,
        labelBehavior: NavigationDestinationLabelBehavior.onlyShowSelected,
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: Colors.transparent,
        useIndicator: true,
        indicatorColor: selectedSurface,
        indicatorShape: selectionShape,
        selectedIconTheme: IconThemeData(color: accent, size: 24),
        selectedLabelTextStyle: TextStyle(color: accent, fontWeight: FontWeight.w600),
        unselectedIconTheme: IconThemeData(color: muted, size: 24),
        unselectedLabelTextStyle: TextStyle(color: muted),
      ),
      scrollbarTheme: ScrollbarThemeData(
        thumbVisibility: const WidgetStatePropertyAll(false),
        trackVisibility: const WidgetStatePropertyAll(false),
        radius: const Radius.circular(8),
        crossAxisMargin: 2,
        mainAxisMargin: 4,
        minThumbLength: 36,
        thickness: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.hovered) ||
                    states.contains(WidgetState.dragged)
                ? 8.0
                : 5.0),
        thumbColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.hovered) ||
                    states.contains(WidgetState.dragged)
                ? accent
                : muted.withValues(alpha: .65)),
      ),
      sliderTheme: base.sliderTheme.copyWith(
        trackHeight: 3,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 20),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: accent,
        linearTrackColor: raised,
        linearMinHeight: 2,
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

/// Retain interactive desktop scrollbars and add a slim, fading indicator
/// on mobile without changing platform scroll physics.
class BrandScrollBehavior extends MaterialScrollBehavior {
  const BrandScrollBehavior();

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    final platform = getPlatform(context);
    if (platform != TargetPlatform.android && platform != TargetPlatform.iOS) {
      return super.buildScrollbar(context, child, details);
    }
    if (axisDirectionToAxis(details.direction) != Axis.vertical) return child;
    return RawScrollbar(
      controller: details.controller,
      interactive: false,
      thumbColor: Theme.of(context).colorScheme.onSurfaceVariant
          .withValues(alpha: .65),
      radius: const Radius.circular(8),
      thickness: 4,
      crossAxisMargin: 2,
      mainAxisMargin: 4,
      minThumbLength: 36,
      child: child,
    );
  }
}

abstract final class BrandSpace {
  static const double xs = 4, sm = 8, md = 12, lg = 16, xl = 24, xxl = 32, hero = 48;
}

abstract final class BrandRadius {
  static const double control = 12, card = 16, panel = 24, hero = 24;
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
