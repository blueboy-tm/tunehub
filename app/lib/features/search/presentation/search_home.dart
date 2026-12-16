import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/features/artwork/application/artwork_access.dart';
import 'package:tunehub_app/features/artwork/presentation/artwork_view.dart';
import 'package:tunehub_app/features/history/application/recently_viewed_controller.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/localization/music_labels.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:tunehub_app/shared/theme/brand.dart';
import 'package:tunehub_app/shared/widgets/design_components.dart';

/// The empty-query home is backed by existing local history only. No
/// recommendation, fake artist data, discovery or playback is started here.
class SearchHome extends ConsumerWidget {
  const SearchHome({super.key, required this.history,
    required this.onSearch, required this.onFocusSearch});
  final List<String> history;
  final ValueChanged<String> onSearch;
  final VoidCallback onFocusSearch;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final recent = ref.watch(recentlyViewedProvider);
    return ListView(
      key: const PageStorageKey('search-home'),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.only(top: BrandSpace.xl, bottom: BrandSpace.xxl),
      children: [
        Container(
          decoration: BoxDecoration(
            gradient: Brand.heroGradient(theme, Directionality.of(context)),
            borderRadius: BorderRadius.circular(BrandRadius.hero),
            border: Border.all(color: theme.colorScheme.outlineVariant),
          ),
          padding: EdgeInsets.all(MediaQuery.sizeOf(context).width >= 900
              ? BrandSpace.xxl : BrandSpace.xl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(header: true, child: Text(l.homeHeading,
                  style: theme.textTheme.headlineLarge)),
              const SizedBox(height: BrandSpace.sm),
              Text(l.homeIntroduction, style: theme.textTheme.bodyLarge),
              const SizedBox(height: BrandSpace.lg),
              FilledButton.icon(
                onPressed: onFocusSearch,
                icon: const Icon(AppIcons.search),
                label: Text(l.searchHomeAction),
              ),
            ],
          ),
        ),
        const SizedBox(height: BrandSpace.xl),
        if (history.isNotEmpty) ...[
          SectionHeading(title: l.recentSearches),
          Wrap(
            spacing: BrandSpace.sm, runSpacing: BrandSpace.sm,
            children: [
              for (final query in history.take(5))
                ActionChip(
                  avatar: const Icon(AppIcons.history, size: 18),
                  label: Text(query, maxLines: 1, overflow: TextOverflow.ellipsis),
                  onPressed: () => onSearch(query),
                ),
            ],
          ),
          const SizedBox(height: BrandSpace.xl),
        ],
        SectionHeading(
          title: l.recentlyViewed,
          action: recent.hasValue && recent.requireValue.isNotEmpty
              ? TextButton(
                  onPressed: () => openAppPage(context, AppPage.recentlyViewed),
                  child: Text(l.viewAllRecent),
                )
              : null,
        ),
        recent.when(
          loading: () => const CatalogSkeleton(rows: 2),
          error: (_, _) => ContentState(
            kind: ContentStateKind.error, message: l.couldNotReadHistory,
            action: TextButton(
              onPressed: () => ref.invalidate(recentlyViewedRecordsProvider),
              child: Text(l.retry),
            ),
          ),
          data: (rows) => rows.isEmpty
              ? ContentState(kind: ContentStateKind.empty,
                  message: l.homeRecentEmpty)
              : _RecentArtwork(rows: rows.take(6).toList()),
        ),
      ],
    );
  }
}

class _RecentArtwork extends ConsumerWidget {
  const _RecentArtwork({required this.rows});
  final List<MusicItem> rows;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final access = ref.watch(artworkAccessProvider);
    final theme = Theme.of(context);
    return LayoutBuilder(builder: (context, constraints) {
      final columns = (constraints.maxWidth / 156).floor().clamp(1, 4).toInt();
      final width = (constraints.maxWidth - (columns - 1) * BrandSpace.md) / columns;
      return Wrap(spacing: BrandSpace.md, runSpacing: BrandSpace.md, children: [
        for (final item in rows)
          SizedBox(
            width: width,
            child: Card(
              margin: EdgeInsets.zero,
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => showDetail(context, item),
                child: Padding(
                  padding: const EdgeInsets.all(BrandSpace.md),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Center(child: Artwork(
                        access: access, item: item,
                        size: (width - 2 * BrandSpace.md - 2).clamp(32.0, 200.0).toDouble(),
                      )),
                      const SizedBox(height: BrandSpace.md),
                      Text(item.name, maxLines: 2, overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium),
                      Text(item.artists.isEmpty ? kindName(context, item.kind) : item.artists.join(', '),
                          maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ]);
    });
  }
}
