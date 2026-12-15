import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/shared/theme/brand.dart';

/// Only local, checked-in vectors. Never mirror or recolor TuneHub masters.
abstract final class BrandAssets {
  static const mark = 'assets/branding/tunehub/svg/mark-color.svg';
  static const darkLogo = 'assets/branding/tunehub/svg/logo-dark.svg';
  static const lightLogo = 'assets/branding/tunehub/svg/logo-light.svg';
  /// Brand-family tints with contrast-adjusted light variants. These remain
  /// candidate development colorways pending official release review.
  static const providerColors = <String, (Color, Color)>{
    'Y': (Color(0xffd60026), Color(0xffff4050)),
    'YM': (Color(0xffd60026), Color(0xffff4050)),
    'Spotify': (Color(0xff087e3c), Color(0xff1ed760)),
    'SC': (Color(0xffb94a00), Color(0xffff7b29)),
  };

  static Color providerColor(String provider, ThemeData theme, {bool muted = false}) {
    final pair = providerColors[provider];
    if (muted || pair == null) return theme.colorScheme.onSurfaceVariant;
    return theme.brightness == Brightness.dark ? pair.$2 : pair.$1;
  }

  static const providers = <String, String>{
    'Y': 'assets/branding/providers/youtube/icon.svg',
    'YM': 'assets/branding/providers/youtube_music/icon.svg',
    'Spotify': 'assets/branding/providers/spotify/icon.svg',
    'SC': 'assets/branding/providers/soundcloud/icon.svg',
  };
}

class TuneHubLogo extends StatelessWidget {
  const TuneHubLogo({super.key, this.compact = false, this.height = 40});
  final bool compact;
  final double height;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    Widget fallback() => const FittedBox(child: Text(Brand.name));
    return Semantics(
      label: Brand.name,
      image: true,
      excludeSemantics: true,
      child: SizedBox(
        width: compact ? height : height * 3.13125,
        height: height,
        child: SvgPicture.asset(
          compact ? BrandAssets.mark : dark ? BrandAssets.darkLogo : BrandAssets.lightLogo,
          fit: BoxFit.contain,
          excludeFromSemantics: true,
          matchTextDirection: false,
          placeholderBuilder: (_) => fallback(),
          errorBuilder: (_, _, _) => fallback(),
        ),
      ),
    );
  }
}

/// Provider identity is independent of playback availability or policy.
class ProviderMark extends StatelessWidget {
  const ProviderMark({super.key, required this.provider, this.size = 24, this.muted = false});
  final String provider;
  final double size;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final name = providerNames[provider] ?? provider;
    final asset = BrandAssets.providers[provider];
    final color = BrandAssets.providerColor(provider, Theme.of(context), muted: muted);
    final twoTone = provider == 'Y' || provider == 'YM';
    Widget fallback() => FittedBox(child: Text(name));
    return Semantics(
      label: name,
      image: true,
      excludeSemantics: true,
      child: SizedBox.square(
        dimension: size,
        child: asset == null
            ? fallback()
            : SvgPicture.asset(
                asset,
                fit: BoxFit.contain,
                excludeFromSemantics: true,
                matchTextDirection: false,
                // Tint only the red region of the two-tone YouTube marks.
                // A whole-picture filter would turn the white details red.
                colorMapper: twoTone ? ProviderAccentMapper(color) : null,
                colorFilter: twoTone ? null : ColorFilter.mode(color, BlendMode.srcIn),
                placeholderBuilder: (_) => fallback(),
                errorBuilder: (_, _, _) => fallback(),
              ),
      ),
    );
  }
}

/// Replace the red asset fill without recoloring its white details. Value
/// equality allows flutter_svg's cache to reuse the parsed colorway.
@immutable
class ProviderAccentMapper extends ColorMapper {
  const ProviderAccentMapper(this.accent);
  final Color accent;

  @override
  Color substitute(String? id, String elementName, String attributeName, Color color) =>
      color == const Color(0xffff0000) ? accent : color;

  @override
  bool operator ==(Object other) =>
      other is ProviderAccentMapper && other.accent == accent;

  @override
  int get hashCode => accent.hashCode;
}
