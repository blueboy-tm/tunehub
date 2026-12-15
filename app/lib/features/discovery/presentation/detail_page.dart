import 'package:flutter/material.dart';
import 'package:tunehub_app/shared/domain/catalog_sort.dart';
import 'package:tunehub_app/shared/application/sort_preferences.dart';
import 'package:tunehub_app/shared/widgets/sort_menu.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:tunehub_app/shared/widgets/brand_assets.dart';
import 'package:tunehub_app/shared/widgets/design_components.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/features/playback/application/playback_controller.dart';
import 'package:tunehub_app/features/playback/application/playback_selection.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/features/artwork/application/artwork_access.dart';
import 'package:tunehub_app/features/discovery/application/detail_controller.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:tunehub_app/features/discovery/application/detail_entry.dart';
import 'package:tunehub_app/core/provider_policy/provider_selection.dart';
import 'package:tunehub_app/features/discovery/application/item_actions_controller.dart';
import 'package:tunehub_app/shared/localization/music_labels.dart';
import 'package:tunehub_app/shared/widgets/music_tiles.dart';
import 'package:tunehub_app/features/artwork/presentation/artwork_view.dart';
import 'package:tunehub_app/shared/widgets/item_actions.dart';
import 'package:tunehub_app/shared/widgets/catalog_anchor.dart';

class DetailScreen extends ConsumerStatefulWidget {
  final DetailEntry entry;
  const DetailScreen({super.key, required this.entry});

  @override
  ConsumerState<DetailScreen> createState() => _DetailScreenState();
}

class _DetailScreenState extends ConsumerState<DetailScreen> {
  ReleaseType _catalogType = ReleaseType.track;
  DetailEntry get entry => widget.entry;
  final _anchor = CatalogAnchor();
  final _sortProjection = CatalogSortProjection();
  final _scroll = ScrollController();
  String _catalogQuery = '';
  final _catalogInput = TextEditingController();

  void _activity(bool active) {
    _sortProjection.busy = active;
    if (!active && _sortProjection.pending && mounted) {
      setState(() => _sortProjection.pending = false);
    }
  }

  void _chooseSort(Object scope, MusicSort sort) {
    if (_scroll.positions.length == 1) _scroll.jumpTo(0);
    ref.read(sortPreferencesProvider.notifier).select(scope, sort);
  }

  @override
  void dispose() {
    _anchor.dispose();
    _scroll.dispose();
    _catalogInput.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
      final viewportSize = MediaQuery.sizeOf(context);
      final view = ref.watch(detailControllerProvider(entry));
      final preferences = ref.watch(sortPreferencesProvider);
      final controller = ref.read(detailControllerProvider(entry).notifier);
      final item = view.item;
      final policy = ref.watch(providerPolicyControllerProvider);
      final playable = selectPlaybackSource(item, policy) != null;
      final isArtist = item.kind == MusicKind.artist;
      _anchor.capture((entry.key, isArtist ? _catalogType : null, _catalogQuery));
      final sections = isArtist
          ? const <MusicKind, List<MusicItem>>{}
          : {for (final kind in MusicKind.values) kind: view.rows(kind)};
      final artistKind = _catalogType == ReleaseType.track
          ? MusicKind.track
          : MusicKind.album;
      final artistRows = isArtist
          ? view
                .rows(artistKind)
                .where((row) => row.releaseType == _catalogType)
                .where((row) => _catalogQuery.isEmpty ||
                    sortText([row.name, ...row.artists].join(' ')).contains(sortText(_catalogQuery)))
                .toList()
          : const <MusicItem>[];
      final statuses = {
        for (final e in (view.snapshot?['providers'] as Map? ?? {}).entries)
          if (view.enabled.contains(e.key)) e.key: e.value,
      };
      return Scaffold(
        appBar: AppBar(
          title: Text(item.name),
          actions: [
            IconButton(
              onPressed: view.loading
                  ? null
                  : controller.refresh,
              icon: const Icon(AppIcons.arrowClockwise),
              tooltip: AppLocalizations.of(context)!.refreshDetails,
            ),
            ItemActions(item: item, entry: entry),
          ],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: viewportSize.width.clamp(0.0, 1000.0).toDouble()),
              child: SortInteraction(
                key: ValueKey((entry.key, isArtist ? _catalogType : null)),
                onActivity: _activity,
                child: CustomScrollView(
                controller: _scroll,
                key: PageStorageKey((
                  'detail-scroll',
                  entry.key,
                  isArtist ? _catalogType : null,
                )),
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsetsDirectional.fromSTEB(
                      20,
                      12,
                      20,
                      0,
                    ),
                    sliver: SliverList.list(
                      children: [
                        CatalogProgress(active: view.loading),
                        if (view.cached)
                          ListTile(
                            leading: const Icon(AppIcons.checkCircle),
                            title: Text(
                              view.isStale
                                  ? AppLocalizations.of(context)!.savedDetailsNeedsRefresh
                                  : AppLocalizations.of(context)!.savedDetails,
                            ),
                          ),
                        if (view.error != null)
                          ListTile(
                            leading: const Icon(AppIcons.info),
                            title: Text(switch (view.error) {
                              'detail_provider_required' => AppLocalizations.of(context)!.detailProviderRequired,
                              'detail_unavailable' => AppLocalizations.of(context)!.detailUnavailable,
                              _ => AppLocalizations.of(context)!.detailRefreshFailed,
                            }),
                            trailing: TextButton(
                              onPressed: controller.retry,
                              child: Text(AppLocalizations.of(context)!.retry),
                            ),
                          ),
                        for (final provider in view.retryableProviders)
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: TextButton.icon(
                              icon: const Icon(AppIcons.arrowClockwise),
                              onPressed: view.loading
                                  ? null
                                  : () => controller.retry(provider: provider),
                              label: Text(
                                AppLocalizations.of(context)!.retryProvider(providerNames[provider] ?? provider),
                              ),
                            ),
                          ),
                        const SizedBox(height: 16),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Artwork(
                              access: ref.watch(artworkAccessProvider),
                              item: item,
                              size: 86,
                              presentation: ArtworkContext.detail,
                              gallery: isArtist,
                              entry:entry,
                            ),
                            const SizedBox(width: 16),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    item.name,
                                    style: Theme.of(
                                      context,
                                    ).textTheme.headlineMedium,
                                  ),
                                  if (item.artists.isNotEmpty)
                                    Text(item.artists.join(', ')),
                                  if (_metadataLine(view)
                                      case final String metadata)
                                    Text(metadata),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 18),
                        ProviderStatus(
                          statuses: statuses,
                        ),
                        const SizedBox(height: 12),
                        if (item.kind == MusicKind.track)
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: FilledButton.icon(
                              onPressed: playable ? () => ref.read(playbackControllerProvider.notifier).playTrack(item) : null,
                              icon: const Icon(AppIcons.play),
                              label: Text(playable
                                  ? AppLocalizations.of(context)!.play
                                  : AppLocalizations.of(context)!.noPlayableSource),
                            ),
                          ),
                        _links(context, item.links, view),
                        if (view.kind == MusicKind.track &&
                            view.possibleSources.isNotEmpty)
                          _possibleSources(context, view),
                        if (item.kind == MusicKind.album &&
                            sections[MusicKind.track]!.length <
                                (view.snapshot?['tracks'] as List? ?? [])
                                    .length)
                          Text(
                            AppLocalizations.of(context)!.partialTracklist,
                          ),
                        if (item.source['alternatives']
                            case final Map alternatives)
                          ExpansionTile(
                            key: PageStorageKey(('detail-versions', entry.key)),
                            title: Text(
                              AppLocalizations.of(context)!.alternateVersions,
                            ),
                            children: [
                              for (final provider in view.priority)
                                for (final url
                                    in (alternatives[provider] as List? ?? [])
                                        .whereType<String>())
                                  ListTile(
                                    leading: ProviderMark(provider: provider, muted: !view.enabled.contains(provider)),
                                    title: Text(providerNames[provider]!),
                                    subtitle: Text(
                                      url,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    enabled: view.enabled.contains(
                                      provider,
                                    ),
                                    onTap: view.enabled.contains(provider)
                                        ? () => _open(context, url)
                                        : null,
                                  ),
                            ],
                          ),
                      ],
                    ),
                  ),
                  if (isArtist)
                    SliverPadding(
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        20,
                        16,
                        20,
                        4,
                      ),
                      sliver: SliverToBoxAdapter(
                        child: Wrap(
                          spacing: 8,
                          children: [
                            for (final type in [
                              ReleaseType.track,
                              ...releaseSections,
                            ])
                              ChoiceChip(
                                label: Text(releaseName(context, type)),
                                selected: type == _catalogType,
                                onSelected: (_) =>
                                    setState(() {
                                      _sortProjection.busy = false;
                                      _catalogType = type;
                                    }),
                              ),
                          ],
                        ),
                      ),
                    ),
                  if (isArtist && (view.rows(artistKind).isNotEmpty || _catalogQuery.isNotEmpty))
                    SliverPadding(
                      padding: const EdgeInsetsDirectional.fromSTEB(20, 8, 20, 4),
                      sliver: SliverToBoxAdapter(
                        child: TextField(
                          key: const Key('artist-catalog-filter'),
                          controller: _catalogInput,
                          onChanged: (value) => setState(() {
                            _catalogQuery = value;
                            _sortProjection.clear();
                          }),
                          decoration: InputDecoration(
                            labelText: AppLocalizations.of(context)!.filterArtistCatalog,
                            prefixIcon: const Icon(AppIcons.search),
                          ),
                        ),
                      ),
                    ),
                  if (isArtist && _catalogQuery.isNotEmpty && artistRows.isEmpty && !view.loading)
                    SliverToBoxAdapter(child: ContentState(
                      kind: ContentStateKind.empty,
                      message: AppLocalizations.of(context)!.sortNoLocalMatches,
                    )),
                  if (view.loading && view.snapshot == null &&
                      item.kind != MusicKind.track)
                    const SliverToBoxAdapter(child: CatalogSkeleton()),
                  if (artistRows.isNotEmpty)
                    SliverPadding(
                      key: ValueKey(('artist-catalog', _catalogType)),
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        20,
                        4,
                        20,
                        0,
                      ),
                      sliver: _section(
                        context,
                        artistKind,
                        artistRows,
                        title: releaseName(context, _catalogType),
                        showHeading: false,
                        preferences: preferences,
                      ),
                    ),
                  for (final section in sections.entries)
                    if (section.value.isNotEmpty)
                      SliverPadding(
                        key: ValueKey(('catalog-section', section.key)),
                        padding: const EdgeInsetsDirectional.fromSTEB(
                          20,
                          20,
                          20,
                          0,
                        ),
                        sliver: _section(context, section.key, section.value,
                            preferences: preferences),
                      ),
                  if (view.alternateTracks.isNotEmpty)
                    SliverPadding(
                      key: const ValueKey('alternate-tracks'),
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        20,
                        20,
                        20,
                        0,
                      ),
                      sliver: _section(
                        context,
                        MusicKind.track,
                        view.alternateTracks,
                        title: AppLocalizations.of(context)!.otherEditionTracks,
                        alternate: true,
                        preferences: preferences,
                      ),
                    ),
                  SliverPadding(
                    padding: const EdgeInsetsDirectional.fromSTEB(
                      20,
                      4,
                      20,
                      32,
                    ),
                    sliver: SliverToBoxAdapter(
                      child: view.canExpand
                          ? Align(
                              child: FilledButton.tonal(
                                onPressed: view.loading
                                    ? null
                                    : controller.loadMore,
                                child: Text(
                                  AppLocalizations.of(context)!.loadMore,
                                ),
                              ),
                            )
                          : null,
                    ),
                  ),
                ],
              ),
              ),
            ),
          ),
        ),
      );
  }

  Widget _section(
    BuildContext context,
    MusicKind kind,
    List<MusicItem> rows, {
    String? title,
    bool showHeading = true,
    bool alternate = false,
    required Map<Object, MusicSort> preferences,
  }) {
    final orderedTracks =
        title == null &&
        entry.item.kind == MusicKind.album &&
        kind == MusicKind.track;
    const heading = 1;
    final sectionId = (kind, alternate, showHeading ? null : _catalogType);
    final sortScope = ('detail', entry.key, sectionId);
    final fields = switch (kind) {
      MusicKind.artist => {SortField.title},
      MusicKind.album => {SortField.title, SortField.releaseDate, SortField.trackCount},
      MusicKind.track => {
        SortField.title, SortField.duration,
        if (orderedTracks) SortField.artist,
        if (!orderedTracks) SortField.releaseDate,
        if (entry.item.kind == MusicKind.artist) SortField.album,
      },
    };
    final options = availableMusicSorts(rows, fields);
    final requested = preferences[sortScope] ?? MusicSort.original;
    final selected = options.contains(requested) ? requested : MusicSort.original;
    final sorted = _sortProjection.project(
      (sortScope, _catalogQuery),
      catalogSortRows(rows, (row) =>
          row.source['presentation_id'] ?? ref.read(itemActionsControllerProvider).keyFor(row)),
      selected,
    );
    final keys = [for (final row in sorted) ValueKey(row.id)];
    final indexes = <Key, int>{
      for (final (index, key) in keys.indexed) key: index + heading,
    };
    final menu = SortMenu(
      key: ValueKey(('catalog-sort', sectionId)),
      options: options,
      selected: selected,
      defaultLabel: orderedTracks ? AppLocalizations.of(context)!.sortOriginalTracks : null,
      onSelected: (sort) => _chooseSort(sortScope, sort),
    );
    return SliverMainAxisGroup(
      key: ValueKey(sectionId),
      slivers: [
        SliverList.builder(
          itemCount: sorted.length + heading,
          findChildIndexCallback: (key) => indexes[key],
          itemBuilder: (context, index) => index == 0
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (showHeading)
                      SectionHeading(title: title ?? kindName(context, kind)),
                    Align(alignment: AlignmentDirectional.centerEnd, child: menu),
                    if (selected != MusicSort.original)
                      Text(AppLocalizations.of(context)!.sortLoadedOnly,
                          style: Theme.of(context).textTheme.bodySmall),
                  ],
                )
              : CatalogAnchorRow(
                  key: keys[index - heading],
                  anchor: _anchor,
                  section: sectionId,
                  identity: keys[index - heading].value,
                  aliases: sorted[index - heading].item.links.values.toSet(),
                  child: ItemTile(
                    item: sorted[index - heading].item,
                    position: orderedTracks ? sorted[index - heading].nativeIndex + 1 : null,
                  ),
                ),
        ),
      ],
    );
  }

  String? _metadataLine(DetailViewState view) {
    final sources = view.snapshot?['sources'];
    if (sources is! Map) return null;
    for (final provider in view.priority.where(
      view.enabled.contains,
    )) {
      for (final source in sources.entries) {
        if (!source.key.toString().startsWith('$provider:') ||
            source.value is! Map) {
          continue;
        }
        final row = source.value as Map;
        final duration = row['duration_ms'];
        final year = row['year'];
        if (duration is int) {
          return _durationLabel(duration);
        }
        if (year is String && year.isNotEmpty) return year;
      }
    }
    return null;
  }

  String _durationLabel(int milliseconds) {
    final time = Duration(milliseconds: milliseconds);
    return '${time.inMinutes}:${(time.inSeconds % 60).toString().padLeft(2, '0')}';
  }

  Widget _possibleSources(BuildContext context, DetailViewState view) {
    String? classification(String? videoType) => switch (videoType) {
      'MUSIC_VIDEO_TYPE_ATV' => AppLocalizations.of(context)!.audioFormat,
      'MUSIC_VIDEO_TYPE_OMV' || 'MUSIC_VIDEO_TYPE_UGC' =>
        AppLocalizations.of(context)!.video,
      _ => null,
    };
    String reasonLabel(String reason) => switch (reason) {
      'multiple_proven_candidates' => AppLocalizations.of(context)!.multipleCompatibleEditions,
      'incomplete_candidate_verification' => AppLocalizations.of(context)!.eligibleSourceCheckFailed,
      _ => AppLocalizations.of(context)!.recordingIdentityUnconfirmed,
    };

    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            AppLocalizations.of(context)!.possibleSources,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          for (final source in view.possibleSources)
            ListTile(
              key: ValueKey(('possible-source', source.provider, source.id)),
              contentPadding: EdgeInsets.zero,
              leading: ProviderMark(provider: source.provider, muted: !view.enabled.contains(source.provider)),
              title: Text(source.title),
              subtitle: Text([
                [
                  providerNames[source.provider] ?? source.provider,
                  if (source.artists.isNotEmpty) source.artists.join(', '),
                  if (source.durationMs case final int ms when ms > 0)
                    _durationLabel(ms),
                  if (classification(source.videoType.isEmpty
                      ? source.searchVideoType : source.videoType)
                      case final String label)
                    label,
                ].join(' · '),
                reasonLabel(source.reason),
              ].join('\n')),
              onTap: canPlaySource(source.provider, source.url, view.enabled)
                  ? () => ref
                      .read(playbackControllerProvider.notifier)
                      .playPossible(
                        provider: source.provider,
                        id: source.id,
                        url: source.url,
                        title: source.title,
                        artists: source.artists,
                        artwork: source.artwork,
                      )
                  : null,
              trailing: IconButton(
                tooltip: AppLocalizations.of(context)!.openInBrowser,
                onPressed: () {
                  if (entry.discovery.enabled.contains(source.provider)) {
                    _open(context, source.url);
                  }
                },
                icon: const Icon(AppIcons.arrowSquareOut, size: 16),
              ),
            ),
        ],
      ),
    );
  }

  Widget _links(BuildContext context, Map<String, String> links, DetailViewState view) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final provider in view.priority.where(links.containsKey))
        OutlinedButton.icon(
          onPressed: view.enabled.contains(provider)
              ? () => _open(context, links[provider]!)
              : null,
          icon: ProviderMark(provider: provider, muted: !view.enabled.contains(provider)),
          label: Text(providerNames[provider]!),
        ),
    ],
  );

  Future<void> _open(BuildContext context, String link) async {
    final uri = Uri.tryParse(link);
    if (uri != null && uri.scheme == 'https' && uri.host.isNotEmpty &&
        uri.userInfo.isEmpty) {
      try {
        final launched = await launchUrl(
          uri,
          mode: LaunchMode.externalApplication,
        );
        entry.discovery.record('browser_launch', {
          'host': uri.host,
          'accepted': launched,
        });
        if (launched) return;
      } catch (error) {
        entry.discovery.record('browser_launch', {
          'host': uri.host,
          'accepted': false,
          'error_type': error.runtimeType.toString(),
        });
      }
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            AppLocalizations.of(context)!.couldNotOpenThisLink,
          ),
        ),
      );
    }
  }
}
