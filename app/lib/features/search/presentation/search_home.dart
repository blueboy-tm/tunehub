import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/features/artwork/application/artwork_access.dart';
import 'package:tunehub_app/features/artwork/presentation/artwork_view.dart';
import 'package:tunehub_app/features/history/application/recently_viewed_controller.dart';
import 'package:tunehub_app/features/playback/application/playback_controller.dart';
import 'package:tunehub_app/features/recommendations/application/home_feed.dart';
import 'package:tunehub_app/features/recommendations/presentation/home_more_page.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/shared/localization/music_labels.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:tunehub_app/shared/theme/brand.dart';
import 'package:tunehub_app/shared/widgets/design_components.dart';

/// A personal music feed, not a recommendation-generation tool.
class SearchHome extends ConsumerStatefulWidget {
  const SearchHome({
    super.key,
    required this.history,
    required this.onSearch,
    required this.onFocusSearch,
  });
  final List<String> history;
  final ValueChanged<String> onSearch;
  final VoidCallback onFocusSearch;

  @override
  ConsumerState<SearchHome> createState() => _SearchHomeState();
}

class _SearchHomeState extends ConsumerState<SearchHome> {
  String? _region;
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final recent = ref.watch(recentlyViewedProvider);
    final tracks = ref.watch(homeRecentTracksProvider);
    final saved = ref.watch(homeSavedTracksProvider);
    final feed = ref.watch(homeFeedProvider);
    final snapshot = feed.asData?.value;
    final shelves = snapshot?.shelves ?? const <HomeTasteShelf>[];
    final artists = homeDiscoveryArtists(shelves, [...tracks, ...saved]);
    final deviceRegion =
        PublicMusicCharts.normalizeRegion(
          View.of(context).platformDispatcher.locale.countryCode ?? '',
        ) ??
        PublicMusicCharts.global;
    final region = _region ?? deviceRegion;
    final chart = ref.watch(homeChartProvider(region));
    void play(MusicItem item) =>
        ref.read(playbackControllerProvider.notifier).playRelatedTrack(item);
    void open(MusicItem item) => showDetail(context, item);
    void more(HomeMorePage page) => Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => page));
    Widget moreAction(HomeMorePage page) => TextButton(
      key: ValueKey('home-view-more-${page.title}'),
      onPressed: () => more(page),
      child: Text(l.searchViewMore),
    );

    return RefreshIndicator(
      onRefresh: () async {
        ref.read(homeRefreshProvider)();
        ref.invalidate(homeChartProvider(region));
      },
      child: ListView(
        key: const PageStorageKey('search-home'),
        physics: const AlwaysScrollableScrollPhysics(),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.only(
          top: BrandSpace.lg,
          bottom: BrandSpace.xxl,
        ),
        children: [
          Semantics(
            header: true,
            child: Text(l.homeHeading, style: theme.textTheme.headlineLarge),
          ),
          const SizedBox(height: BrandSpace.lg),
          if (tracks.isNotEmpty) ...[
            SectionHeading(
              title: l.homeListenAgain,
              action: tracks.length > 6
                  ? moreAction(
                      HomeMorePage(title: l.homeListenAgain, initial: tracks),
                    )
                  : null,
            ),
            _HomeArtwork(rows: tracks.take(6).toList(), onTap: play),
            const SizedBox(height: BrandSpace.xl),
          ] else if (saved.isNotEmpty) ...[
            SectionHeading(
              title: l.homeFromLibrary,
              action: saved.length > 6
                  ? moreAction(
                      HomeMorePage(
                        title: l.homeFromLibrary,
                        initial: saved,
                        closedCollection: true,
                      ),
                    )
                  : null,
            ),
            _HomeArtwork(
              rows: saved.take(6).toList(),
              onTap: (item) {
                ref
                    .read(playbackControllerProvider.notifier)
                    .playCollection(saved, saved.indexOf(item));
              },
            ),
            const SizedBox(height: BrandSpace.xl),
          ],
          for (final shelf in shelves) ...[
            SectionHeading(
              title: l.homeInspiredBy(
                shelf.seed.artists.firstOrNull ?? shelf.seed.name,
              ),
              action: moreAction(
                HomeMorePage(
                  title: l.homeInspiredBy(
                    shelf.seed.artists.firstOrNull ?? shelf.seed.name,
                  ),
                  initial: shelf.tracks,
                  seeds: [shelf.seed],
                  anchorTracks: shelf.tracks,
                ),
              ),
            ),
            _HomeArtwork(rows: shelf.tracks.take(6).toList(), onTap: play),
            const SizedBox(height: BrandSpace.xl),
          ],
          if (artists.isNotEmpty) ...[
            SectionHeading(
              title: l.homeDiscoverArtists,
              action: moreAction(
                HomeMorePage(
                  title: l.homeDiscoverArtists,
                  initial: artists,
                  discoverArtists: true,
                  seeds: shelves.map((s) => s.seed).toList(),
                  anchorTracks: shelves.expand((s) => s.tracks).toList(),
                  familiar: [...tracks, ...saved],
                ),
              ),
            ),
            _HomeArtwork(rows: artists.take(6).toList(), onTap: open),
            const SizedBox(height: BrandSpace.xl),
          ],
          if (shelves.isEmpty) ...[
            SectionHeading(title: l.recommendationsForYou),
            Text(
              feed.isLoading || snapshot?.loading == true
                  ? l.homePersonalLoading
                  : l.homePersonalEmpty,
              style: theme.textTheme.bodyMedium,
            ),
            if (tracks.isEmpty && saved.isEmpty)
              TextButton.icon(
                onPressed: widget.onFocusSearch,
                icon: const Icon(AppIcons.search),
                label: Text(l.searchHomeAction),
              ),
            const SizedBox(height: BrandSpace.xl),
          ],
          if (widget.history.isNotEmpty) ...[
            SectionHeading(title: l.recentSearches),
            Wrap(
              spacing: BrandSpace.sm,
              runSpacing: BrandSpace.sm,
              children: [
                for (final query in widget.history.take(5))
                  ActionChip(
                    avatar: const Icon(AppIcons.history, size: 18),
                    label: Text(
                      query,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onPressed: () => widget.onSearch(query),
                  ),
              ],
            ),
            const SizedBox(height: BrandSpace.xl),
          ],
          SectionHeading(title: l.recentlyViewed),
          recent.when(
            loading: () => const CatalogSkeleton(rows: 2),
            error: (_, _) => ContentState(
              kind: ContentStateKind.error,
              message: l.couldNotReadHistory,
              action: TextButton(
                onPressed: () => ref.invalidate(recentlyViewedRecordsProvider),
                child: Text(l.retry),
              ),
            ),
            data: (rows) => rows.isEmpty
                ? ContentState(
                    kind: ContentStateKind.empty,
                    message: l.homeRecentEmpty,
                  )
                : _HomeArtwork(rows: rows.take(6).toList(), onTap: open),
          ),
          const SizedBox(height: BrandSpace.xl),
          Row(
            children: [
              Expanded(child: SectionHeading(title: l.homeRegionalTrending)),
              PopupMenuButton<String>(
                tooltip: l.recommendationsRegion,
                initialValue: region,
                onSelected: (code) => setState(() => _region = code),
                itemBuilder: (_) => [
                  for (final code in {
                    deviceRegion,
                    'GLOBAL',
                    'TR',
                    'IR',
                    'US',
                    'GB',
                    'DE',
                  })
                    PopupMenuItem(value: code, child: Text(code)),
                ],
                child: Padding(
                  padding: const EdgeInsets.all(BrandSpace.sm),
                  child: Text(region, style: theme.textTheme.labelLarge),
                ),
              ),
            ],
          ),
          chart.when(
            loading: () => Text(l.homeChartLoading),
            error: (_, _) => Text(l.recommendationsChartUnavailable),
            data: (data) => data == null
                ? Text(l.recommendationsChartUnavailable)
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        data.source == ChartSource.appleMusic
                            ? l.recommendationsAppleChart(data.region)
                            : l.recommendationsListenBrainzChart,
                        style: theme.textTheme.bodySmall,
                      ),
                      if (data.items.length > 10)
                        Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: TextButton(
                            onPressed: () async {
                              final query = await Navigator.of(context)
                                  .push<String>(
                                    MaterialPageRoute(
                                      builder: (_) =>
                                          HomeChartPage(chart: data),
                                    ),
                                  );
                              if (query != null && mounted) {
                                widget.onSearch(query);
                              }
                            },
                            child: Text(l.searchViewMore),
                          ),
                        ),
                      for (final track in data.items.take(10))
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: SizedBox(
                            width: 36,
                            child: Text(
                              MaterialLocalizations.of(
                                context,
                              ).formatDecimal(track.rank),
                              textAlign: TextAlign.center,
                            ),
                          ),
                          title: Text(
                            track.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            track.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: const Icon(AppIcons.search, size: 20),
                          onTap: () =>
                              widget.onSearch('${track.title} ${track.artist}'),
                        ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

class _HomeArtwork extends ConsumerWidget {
  const _HomeArtwork({required this.rows, required this.onTap});
  final List<MusicItem> rows;
  final ValueChanged<MusicItem> onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final access = ref.watch(artworkAccessProvider);
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = (constraints.maxWidth / 150)
            .floor()
            .clamp(1, 6)
            .toInt();
        final width =
            (constraints.maxWidth - (columns - 1) * BrandSpace.md) / columns;
        return Wrap(
          spacing: BrandSpace.md,
          runSpacing: BrandSpace.md,
          children: [
            for (final item in rows)
              SizedBox(
                width: width,
                child: Card(
                  margin: EdgeInsets.zero,
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => onTap(item),
                    child: Padding(
                      padding: const EdgeInsets.all(BrandSpace.sm),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Center(
                            child: Artwork(
                              access: access,
                              item: item,
                              size: (width - 2 * BrandSpace.sm - 2)
                                  .clamp(32.0, 220.0)
                                  .toDouble(),
                            ),
                          ),
                          const SizedBox(height: BrandSpace.sm),
                          Text(
                            item.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium,
                          ),
                          Text(
                            item.artists.isEmpty
                                ? kindName(context, item.kind)
                                : item.artists.join(', '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
