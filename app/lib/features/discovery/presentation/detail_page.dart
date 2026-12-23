import 'package:flutter/material.dart';
import 'package:tunehub_app/features/discovery/domain/detail_facts.dart';
import 'package:tunehub_app/shared/theme/brand.dart';
import 'package:tunehub_app/shared/navigation/navigation.dart';
import 'package:tunehub_app/features/discovery/domain/public_provider_page.dart';
import 'package:tunehub_app/shared/domain/catalog_sort.dart';
import 'package:tunehub_app/shared/application/sort_preferences.dart';
import 'package:tunehub_app/shared/widgets/sort_menu.dart';
import 'package:tunehub_app/shared/theme/app_icons.dart';
import 'package:tunehub_app/shared/widgets/brand_assets.dart';
import 'package:tunehub_app/shared/widgets/design_components.dart';
import 'package:tunehub_app/l10n/generated/app_localizations.dart';
import 'package:tunehub_app/features/library/presentation/saved_item_action.dart';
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
import 'package:tunehub_app/features/library/presentation/add_to_collection.dart';
import 'package:tunehub_app/features/library/presentation/personal_artwork.dart';
import 'package:tunehub_app/shared/widgets/item_actions.dart';
import 'package:tunehub_app/shared/widgets/context_actions.dart';
import 'package:tunehub_app/features/playback/application/playback_discovery.dart';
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
  final _catalogFocus = FocusNode();
  double? _unfilteredOffset;
  bool _compactTitle = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_updateTitle);
  }

  void _updateTitle() {
    final compact = _scroll.hasClients && _scroll.offset > 150;
    if (!mounted || compact == _compactTitle) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final next = _scroll.hasClients && _scroll.offset > 150;
      if (next != _compactTitle) setState(() => _compactTitle = next);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _filterCatalog(String value) {
    final wasEmpty = _catalogQuery.trim().isEmpty;
    final empty = value.trim().isEmpty;
    if (wasEmpty && !empty && _scroll.hasClients) {
      _unfilteredOffset = _scroll.offset;
    }
    setState(() {
      _catalogQuery = value;
      _sortProjection.clear();
    });
    if (!wasEmpty && empty && _unfilteredOffset != null) {
      final offset = _unfilteredOffset!;
      final category = _catalogType;
      _unfilteredOffset = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients || _catalogType != category ||
            _catalogQuery.trim().isNotEmpty) {
          return;
        }
        final position = _scroll.position;
        if (position.hasContentDimensions && !position.isScrollingNotifier.value) {
          _scroll.jumpTo(offset.clamp(position.minScrollExtent, position.maxScrollExtent).toDouble());
        }
      });
    }
  }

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
    _scroll.removeListener(_updateTitle);
    _scroll.dispose();
    _catalogInput.dispose();
    _catalogFocus.dispose();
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
      final albumTracks = item.kind == MusicKind.album
          ? sections[MusicKind.track]!.where((track) =>
              track.source['candidate'] != true &&
              !(track.matchStatus?.startsWith('possible') ?? false)).toList()
          : const <MusicItem>[];
      final canDiscover = ref.watch(playbackDiscoveryEntryProvider) != null;
      final canPlayAlbum = !view.loading && albumTracks.any((track) =>
          selectPlaybackSource(track, policy) != null ||
          (canDiscover && canDiscoverPlayback(track, policy)));
      void playAlbum({bool shuffle = false}) =>
          ref.read(playbackControllerProvider.notifier).playAll(albumTracks,
            context: item.name, shuffle: shuffle);
      final artistKind = _catalogType == ReleaseType.track
          ? MusicKind.track
          : MusicKind.album;
      final artistRows = isArtist
          ? view
                .rows(artistKind)
                .where((row) => row.releaseType == _catalogType)
                .where((row) => matchesLoadedCatalog(row, _catalogQuery, view.enabled))
                .toList()
          : const <MusicItem>[];
      final statuses = {
        for (final e in (view.snapshot?['providers'] as Map? ?? {}).entries)
          if (view.enabled.contains(e.key)) e.key: e.value,
      };
      return Scaffold(
        appBar: AppBar(
          title: Text(_compactTitle ? item.name : kindName(context, item.kind),
              maxLines: 1, overflow: TextOverflow.ellipsis),
          actions: [
            ItemActions(item: item, entry: entry, origin: ItemActionOrigin.detail,
              onPlay: canPlayAlbum ? playAlbum : null,
              onShuffleAlbum: canPlayAlbum && albumTracks.length > 1 ? () => playAlbum(shuffle: true) : null),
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
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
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
                        _hero(context, view, playable, canPlayAlbum ? playAlbum : null),
                        const SizedBox(height: BrandSpace.lg),
                        _sourcePanel(context, view, statuses),
                        if (view.kind == MusicKind.track &&
                            view.possibleSources.isNotEmpty)
                          _possibleSources(context, view),
                        if (item.kind == MusicKind.album &&
                            (view.loading || view.retryableProviders.isNotEmpty ||
                              sections[MusicKind.track]!.length < (view.snapshot?['tracks'] as List? ?? []).length ||
                              (DetailFacts.read(item, view.snapshot?['sources'] as Map?, view.priority, view.enabled).trackCount ?? 0) > sections[MusicKind.track]!.length))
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
                                    onTap: view.enabled.contains(provider) &&
                                            publicProviderPage(provider, url) != null
                                        ? () => _open(context, provider, url)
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
                          spacing: BrandSpace.sm,
                          runSpacing: BrandSpace.sm,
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
                                      _unfilteredOffset = null;
                                    }),
                              ),
                          ],
                        ),
                      ),
                    ),
                  if (isArtist)
                    SliverPadding(
                      padding: const EdgeInsetsDirectional.fromSTEB(20, 8, 20, 4),
                      sliver: SliverToBoxAdapter(
                        child: TextField(
                          key: const Key('artist-catalog-filter'),
                          controller: _catalogInput,
                          focusNode: _catalogFocus,
                          textInputAction: TextInputAction.search,
                          onTapOutside: (_) => _catalogFocus.unfocus(),
                          onSubmitted: (_) => _catalogFocus.unfocus(),
                          onChanged: _filterCatalog,
                          decoration: InputDecoration(
                            labelText: AppLocalizations.of(context)!.filterArtistCatalog,
                            prefixIcon: const Icon(AppIcons.search),
                            suffixIcon: _catalogQuery.isEmpty ? null : IconButton(
                              tooltip: AppLocalizations.of(context)!.clearSearch,
                              icon: const Icon(AppIcons.x),
                              onPressed: () {
                                _catalogInput.clear();
                                _filterCatalog('');
                              },
                            ),
                            helperText: AppLocalizations.of(context)!.sortLoadedOnly,
                            helperMaxLines: 2,
                          ),
                        ),
                      ),
                    ),
                  if (isArtist && artistRows.isEmpty && !view.loading && view.snapshot != null)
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
    final tracks = kind == MusicKind.track ? sorted.map((row) => row.item).toList(growable: false) : null;
    final artistTracks = entry.item.kind == MusicKind.artist && tracks != null;
    final policy = ref.watch(providerPolicyControllerProvider);
    final canDiscover = ref.watch(playbackDiscoveryEntryProvider) != null;
    final playableTracks = artistTracks ? tracks.where((track) =>
        track.source['candidate'] != true &&
        !(track.matchStatus?.startsWith('possible') ?? false) &&
        (selectPlaybackSource(track, policy) != null ||
          (canDiscover && canDiscoverPlayback(track, policy)))).toList() : <MusicItem>[];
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
    if (entry.item.kind == MusicKind.artist && kind == MusicKind.album &&
        MediaQuery.sizeOf(context).width >= 360 &&
        MediaQuery.textScalerOf(context).scale(14) <= 21) {
      final access = ref.watch(artworkAccessProvider);
      final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
      return SliverMainAxisGroup(
        key: ValueKey(sectionId),
        slivers: [
          SliverToBoxAdapter(child: Align(alignment: AlignmentDirectional.centerEnd, child: menu)),
          SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 220,
              mainAxisSpacing: BrandSpace.md,
              crossAxisSpacing: BrandSpace.md,
              mainAxisExtent: 166 + 84 * scale,
            ),
            itemCount: sorted.length,
            findChildIndexCallback: (key) {
              final index = indexes[key];
              return index == null ? null : index - heading;
            },
            itemBuilder: (context, index) {
              final row = sorted[index];
              final item = row.item;
              final facts = DetailFacts.read(item, null,
                  item.links.keys.toList(), item.links.keys.toSet());
              final menuKey = GlobalKey<ContextActionsButtonState>();
              return CatalogAnchorRow(
                key: keys[index], anchor: _anchor, section: sectionId,
                identity: row.id, aliases: item.links.values.toSet(),
                child: Card(
                  margin: EdgeInsets.zero,
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => showDetail(context, item),
                    onSecondaryTap: () => menuKey.currentState?.open(),
                    onLongPress: () => menuKey.currentState?.open(),
                    child: Padding(
                      padding: const EdgeInsets.all(BrandSpace.sm),
                      child: LayoutBuilder(builder: (context, constraints) => Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Center(child: PersonalArtwork(access: access, item: item,
                              size: constraints.maxWidth.clamp(0.0, 136.0).toDouble())),
                          const SizedBox(height: BrandSpace.sm),
                          Row(children: [
                            Expanded(child: Text(item.name, maxLines: 2, overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleSmall)),
                            ItemActions(item: item, menuKey: menuKey),
                          ]),
                          if (facts.date != null)
                            Text(facts.date!, maxLines: 1, overflow: TextOverflow.ellipsis),
                        ],
                      )),
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      );
    }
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
                    if (artistTracks)
                      FilledButton.icon(
                        key: const Key('artist-play-all'),
                        onPressed: playableTracks.isEmpty ? null : () => ref
                            .read(playbackControllerProvider.notifier)
                            .playAll(playableTracks, context: entry.item.name),
                        icon: const Icon(AppIcons.play),
                        label: Text(AppLocalizations.of(context)!.artistPlayAll),
                      ),
                    Align(alignment: AlignmentDirectional.centerEnd, child: menu),
                    if (selected != MusicSort.original && showHeading)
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
                    compact: kind == MusicKind.track,
                    showInlinePlay: true,
                    relatedPlayback: artistTracks,
                    playbackContext: tracks,
                    playbackIndex: kind == MusicKind.track ? index - heading : null,
                    playbackLabel: title ?? kindName(context, kind),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _hero(BuildContext context, DetailViewState view, bool playable, VoidCallback? playAlbum) {
    final item = view.item;
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final access = ref.watch(artworkAccessProvider);
    final facts = DetailFacts.read(item, view.snapshot?['sources'] as Map?, view.priority, view.enabled);
    final canFind = canDiscoverPlayback(item, ref.watch(providerPolicyControllerProvider));
    final sourcePicker = ref.watch(sourcePickerOpenerProvider);
    return Container(
      padding: const EdgeInsets.all(BrandSpace.lg),
      decoration: BoxDecoration(
        gradient: Brand.panelGradient(theme),
        borderRadius: BorderRadius.circular(BrandRadius.hero),
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: LayoutBuilder(builder: (context, constraints) {
        final stacked = constraints.maxWidth < 460 || MediaQuery.textScalerOf(context).scale(14) > 21;
        final artwork = PersonalArtwork(access: access, item: item,
          size: stacked ? constraints.maxWidth.clamp(0.0, 184.0).toDouble() : 192,
          presentation: ArtworkContext.detail, gallery: item.kind == MusicKind.artist, entry: entry);
        final info = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(item.kind == MusicKind.album ? releaseName(context, item.releaseType) : kindName(context, item.kind),
                style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.primary)),
            const SizedBox(height: BrandSpace.sm),
            Semantics(header: true, child: Text(item.name, style: theme.textTheme.headlineMedium)),
            if (item.artists.isNotEmpty) Text(item.artists.join(', '), style: theme.textTheme.bodyLarge),
            if (facts.album case final String album) Text(album, style: theme.textTheme.bodyMedium),
            const SizedBox(height: BrandSpace.md),
            Wrap(spacing: BrandSpace.md, runSpacing: BrandSpace.sm, children: [
              if (facts.date case final String date) Text(l.detailReleaseDate(date)),
              if (facts.durationMs case final int duration) Text(l.detailDuration(_durationLabel(duration))),
              if (facts.trackCount case final int count) Text(l.detailReportedTracks(count)),
              if (facts.isrc case final String code) Text(l.detailRecordingCode(code)),
            ]),
            if (item.kind == MusicKind.track)
              AddToCollectionButton(item: item)
            else SavedItemButton(item: item),
            if (item.kind == MusicKind.album)
              FilledButton.icon(
                key: const Key('hero-play-album'),
                onPressed: playAlbum,
                icon: const Icon(AppIcons.play),
                label: Text(l.contextPlayAlbum),
              ),
            if (item.kind == MusicKind.track) ...[
              const SizedBox(height: BrandSpace.lg),
              FilledButton.icon(
                onPressed: playable || canFind ? () => ref.read(playbackControllerProvider.notifier).playTrack(item) : null,
                icon: const Icon(AppIcons.play),
                label: Text(playable ? l.play : canFind ? l.findPlayableSource : l.noPlayableSource),
              ),
              if (sourcePicker != null && (playable || canFind)) ...[
                const SizedBox(height: BrandSpace.sm),
                OutlinedButton.icon(onPressed: () => sourcePicker(context, item),
                    icon: const Icon(AppIcons.arrowsClockwise), label: Text(l.sourceSelection)),
              ],
            ],
          ],
        );
        return stacked
            ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Center(child: artwork), const SizedBox(height: BrandSpace.lg), info,
              ])
            : Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                artwork, const SizedBox(width: BrandSpace.xl), Expanded(child: info),
              ]);
      }),
    );
  }

  Widget _sourcePanel(BuildContext context, DetailViewState view, Map statuses) {
    final l = AppLocalizations.of(context)!;
    final links = view.item.links;
    final playback = <String, String>{
      if (view.kind == MusicKind.track)
        for (final p in view.priority.where(links.containsKey))
          if (canPlaySource(p, links[p]!, view.enabled) &&
              (view.item.source['candidate'] != true || p == 'SC' && links.length == 1))
            p: links[p]!,
    };
    final other = Map<String, String>.of(links)..removeWhere((p, _) => playback.containsKey(p));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (playback.isNotEmpty) ...[
        SectionHeading(title: l.detailEligibleSources),
        _links(context, playback, view),
      ],
      if (other.isNotEmpty) ...[
        SectionHeading(title: l.detailReferenceSources),
        _links(context, other, view),
      ],
      ExpansionTile(
        key: PageStorageKey(('detail-status', entry.key)),
        title: Text(l.searchSourceStatus),
        children: [Padding(padding: const EdgeInsets.all(BrandSpace.sm),
            child: ProviderStatus(statuses: statuses))],
      ),
    ]);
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
                onPressed: view.enabled.contains(source.provider) &&
                    publicProviderPage(source.provider, source.url) != null ? () {
                  if (entry.discovery.enabled.contains(source.provider)) {
                    _open(context, source.provider, source.url);
                  }
                } : null,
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
          onPressed: view.enabled.contains(provider) &&
                  publicProviderPage(provider, links[provider]) != null
              ? () => _open(context, provider, links[provider]!)
              : null,
          icon: ProviderMark(provider: provider, muted: !view.enabled.contains(provider)),
          label: Text(providerNames[provider]!),
        ),
    ],
  );

  Future<void> _open(BuildContext context, String provider, String link) async {
    final uri = entry.discovery.enabled.contains(provider) ? publicProviderPage(provider, link) : null;
    if (uri != null) {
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
