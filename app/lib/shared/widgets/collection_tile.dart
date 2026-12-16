import 'package:flutter/material.dart';

import '../../l10n/generated/app_localizations.dart';
import '../theme/app_icons.dart';
import '../theme/brand.dart';

/// Artwork keeps a fixed footprint while resolving or falling back.
class CollectionTile extends StatelessWidget {
  const CollectionTile({
    super.key,
    required this.title,
    required this.subtitle,
    required this.artwork,
    required this.actions,
    this.onTap,
    this.onMenu,
    this.grid = false,
    this.current = false,
    this.playing = false,
  });

  final String title, subtitle;
  final Widget Function(double size) artwork;
  final Widget actions;
  final VoidCallback? onTap, onMenu;
  final bool grid, current, playing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final l = AppLocalizations.of(context)!;
    final name = Text(
      title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.titleSmall?.copyWith(
        color: current ? colors.primary : null,
      ),
    );
    final labels = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        name,
        if (subtitle.isNotEmpty)
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
      ],
    );
    final indicator = current
        ? Tooltip(
            message: playing ? l.playingThisTrack : l.currentTrack,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(start: 4),
              child: Icon(
                playing ? AppIcons.playing : AppIcons.pause,
                size: 16,
                color: colors.primary,
              ),
            ),
          )
        : const SizedBox.shrink();
    final radius = BorderRadius.circular(BrandRadius.control);
    return Material(
      color: current
          ? colors.primary.withValues(alpha: .08)
          : Colors.transparent,
      borderRadius: radius,
      child: InkWell(
        borderRadius: radius,
        onTap: onTap,
        onLongPress: onMenu,
        onSecondaryTap: onMenu,
        child: grid
            ? LayoutBuilder(
                builder: (context, constraints) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    artwork(constraints.maxWidth),
                    Row(
                      children: [
                        Expanded(child: labels),
                        indicator,
                        actions,
                      ],
                    ),
                  ],
                ),
              )
            : Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(8, 6, 4, 6),
                child: Row(
                  children: [
                    artwork(52),
                    const SizedBox(width: 12),
                    Expanded(child: labels),
                    indicator,
                    actions,
                  ],
                ),
              ),
      ),
    );
  }
}

class CollectionGrid extends StatelessWidget {
  const CollectionGrid({super.key, required this.delegate});
  final SliverChildDelegate delegate;

  @override
  Widget build(BuildContext context) => SliverLayoutBuilder(
    builder: (context, constraints) {
      const gap = 16.0;
      final width = constraints.crossAxisExtent;
      final columns = (width / 180).round().clamp(1, 7);
      final tileWidth = (width - (columns - 1) * gap) / columns;
      final labels = MediaQuery.textScalerOf(context).scale(42) + 8;
      return SliverGrid(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          crossAxisSpacing: gap,
          mainAxisSpacing: gap,
          mainAxisExtent: tileWidth + labels.clamp(48.0, double.infinity),
        ),
        delegate: delegate,
      );
    },
  );
}

class CollectionArtworkPlaceholder extends StatelessWidget {
  const CollectionArtworkPlaceholder({
    super.key,
    required this.size,
    required this.icon,
  });
  final double size;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SizedBox.square(
      dimension: size,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(BrandRadius.control),
        ),
        child: Center(
          child: Icon(icon, size: size * .44, color: colors.onSurfaceVariant),
        ),
      ),
    );
  }
}
