import 'package:flutter/material.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/theme/brand.dart';

/// A presentation-only heading. Supply a real action when one exists;
/// future sort controls use this slot, not a disabled placeholder.
class SectionHeading extends StatelessWidget {
  const SectionHeading({super.key, required this.title, this.action});
  final String title;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: BrandSpace.sm),
    child: Row(
      children: [
        Expanded(
          child: Semantics(
            header: true,
            child: Text(title, style: Theme.of(context).textTheme.titleLarge),
          ),
        ),
        if (action != null) ...[const SizedBox(width: BrandSpace.sm), action!],
      ],
    ),
  );
}

enum ContentStateKind { loading, empty, error }

/// Renders only the state supplied by the feature. No retries, I/O, fake
/// percentages or skeleton geometry policies in this shared widget.
class ContentState extends StatelessWidget {
  const ContentState({super.key, required this.kind, required this.message, this.action});
  factory ContentState.loading(BuildContext context) => ContentState(
    kind: ContentStateKind.loading,
    message: AppLocalizations.of(context)!.loadingContent,
  );

  final ContentStateKind kind;
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final indicator = switch (kind) {
      ContentStateKind.loading when !reduceMotion => SizedBox.square(
        dimension: 24,
        child: CircularProgressIndicator(strokeWidth: 2, semanticsLabel: message),
      ),
      ContentStateKind.loading => Icon(AppIcons.hourglassHigh, color: colors.onSurfaceVariant),
      ContentStateKind.empty => Icon(AppIcons.musicNote, color: colors.onSurfaceVariant),
      ContentStateKind.error => Icon(AppIcons.info, color: colors.error),
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(BrandSpace.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ExcludeSemantics(child: indicator),
            const SizedBox(height: BrandSpace.sm),
            Semantics(
              liveRegion: kind != ContentStateKind.empty,
              child: Text(message, textAlign: TextAlign.center, style: theme.textTheme.bodyMedium),
            ),
            if (action != null) ...[const SizedBox(height: BrandSpace.sm), action!],
          ],
        ),
      ),
    );
  }
}


/// Fixed-size, noninteractive placeholders; deliberately static even when
/// animations are enabled. No artificial progress or network requests.
class CatalogSkeleton extends StatelessWidget {
  const CatalogSkeleton({super.key, this.rows = 3});
  final int rows;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Widget block(double height, {double? width}) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(BrandRadius.control),
      ),
    );
    return Semantics(
      liveRegion: true,
      label: AppLocalizations.of(context)!.loadingContent,
      child: ExcludeSemantics(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < rows; i++)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: BrandSpace.md, vertical: BrandSpace.sm,
                ),
                child: Row(
                  children: [
                    block(44, width: 44),
                    const SizedBox(width: BrandSpace.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          FractionallySizedBox(widthFactor: .72, child: block(14)),
                          const SizedBox(height: BrandSpace.sm),
                          FractionallySizedBox(widthFactor: .42, child: block(10)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Reserve the progress slot during idle/active transitions.
class CatalogProgress extends StatelessWidget {
  const CatalogProgress({super.key, required this.active});
  final bool active;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 4,
    child: active
        ? MediaQuery.disableAnimationsOf(context)
            ? Semantics(
                label: AppLocalizations.of(context)!.loadingContent,
                child: ColoredBox(color: Theme.of(context).colorScheme.primary),
              )
            : LinearProgressIndicator(
                semanticsLabel: AppLocalizations.of(context)!.loadingContent,
              )
        : null,
  );
}
