import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../shared/domain/catalog_sort.dart';
import '../../../shared/localization/music_labels.dart';
import '../../../shared/navigation/navigation.dart';
import '../../../shared/theme/app_icons.dart';
import '../../../shared/theme/brand.dart';
import '../../../shared/widgets/catalog_anchor.dart';
import '../../../shared/widgets/collection_tile.dart';
import '../../../shared/widgets/context_actions.dart';
import '../../../shared/widgets/item_actions.dart';
import '../../../shared/widgets/sort_menu.dart';
import '../../artwork/application/artwork_access.dart';
import '../../artwork/presentation/artwork_view.dart';
import '../../history/application/listening_history_controller.dart';
import '../../playback/application/playback_controller.dart';
import '../../playback/application/playback_discovery.dart';
import '../../playback/application/playback_selection.dart';
import '../../playback/domain/playback_backend.dart';
import '../../playback/presentation/queue_sheet.dart';
import '../../settings/application/provider_policy_controller.dart';
import '../application/library_dependencies.dart';
import '../application/local_track_attachments.dart';
import '../domain/local_track_attachment.dart';
import '../domain/local_track_reference.dart';
import '../application/library_editor.dart';
import '../application/playlists_controller.dart';
import '../application/saved_items_controller.dart';
import '../data/custom_cover_import.dart';
import '../domain/custom_cover.dart';
import '../domain/library_browse.dart';
import '../domain/library_entry.dart';
import '../domain/library_repository.dart';
import 'add_track_by_link.dart';
import 'add_local_track.dart';
import 'offline_storage_manager.dart';
import 'download_manager_page.dart';
import 'personal_artwork.dart';
import 'playlist_actions.dart';
import 'playlists_page.dart';

String librarySortLabel(AppLocalizations l, LibrarySort sort) => switch (sort) {
  LibrarySort.addedNewest => l.librarySortAddedNewest,
  LibrarySort.addedOldest => l.librarySortAddedOldest,
  LibrarySort.titleAsc => l.sortTitleAsc,
  LibrarySort.titleDesc => l.sortTitleDesc,
  LibrarySort.artistAsc => l.sortArtistAsc,
  LibrarySort.artistDesc => l.sortArtistDesc,
  LibrarySort.playedNewest => l.librarySortPlayedNewest,
  LibrarySort.playedOldest => l.librarySortPlayedOldest,
};

enum _Category {
  tracks(MusicKind.track),
  albums(MusicKind.album),
  artists(MusicKind.artist),
  playlists(null);

  const _Category(this.kind);
  final MusicKind? kind;

  String label(AppLocalizations l) => switch (this) {
    tracks => l.tracks,
    albums => l.albums,
    artists => l.artists,
    playlists => l.playlists,
  };
}

class LibraryPage extends ConsumerStatefulWidget {
  const LibraryPage({super.key});

  @override
  ConsumerState<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends ConsumerState<LibraryPage> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _pages = PageStorageBucket();
  final _anchor = CatalogAnchor();
  final _scrolls = {
    for (final category in _Category.values) category: ScrollController(),
  };
  final _sorts = <_Category, LibrarySort>{};
  final _grid = <_Category, bool>{};
  final _queries = <_Category, String>{};
  final _availability = <_Category>{};
  _Category _category = _Category.tracks;
  bool _searchOpen = false,
      _interacting = false,
      _pending = false,
      _creating = false;
  List<LibraryBrowseRow> _previous = const [];

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    _anchor.dispose();
    for (final controller in _scrolls.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void _change(VoidCallback work) {
    final scroll = _scrolls[_category]!;
    if (scroll.hasClients) scroll.jumpTo(0);
    setState(() {
      _previous = const [];
      _pending = false;
      work();
    });
  }

  void _select(_Category next) {
    if (next == _category) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _category = next;
      _search.text = _queries[next] ?? '';
      _interacting = false;
      _pending = false;
      _previous = const [];
    });
  }

  void _toggleSearch() {
    if (_searchOpen) {
      _searchFocus.unfocus();
      _change(() {
        _searchOpen = false;
        _queries.remove(_category);
        _search.clear();
      });
    } else {
      final scroll = _scrolls[_category]!;
      if (scroll.hasClients && scroll.offset > kToolbarHeight) {
        scroll.jumpTo(kToolbarHeight);
      }
      setState(() => _searchOpen = true);
      _searchFocus.requestFocus();
    }
  }

  Future<void> _createPlaylist() async {
    if (_creating) return;
    setState(() => _creating = true);
    try {
      final name = await playlistNameDialog(context);
      if (!mounted || name == null) return;
      int? id;
      final ok = await playlistWrite(context, () async {
        id = await ref.read(playlistsControllerProvider).create(name);
      });
      if (!mounted || !ok) return;
      _select(_Category.playlists);
      await Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => PlaylistPage(id: id!)));
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final kind = _category.kind;
    final query = _queries[_category] ?? '';
    final label = _category.label(l);
    final canImport = ref.watch(libraryRepositoryProvider) != null;
    final showPlaylists = ref.watch(playlistRepositoryProvider) != null;
    final showHistory = ref.watch(listeningHistoryRepositoryProvider) != null;
    final playlistState = showPlaylists ? ref.watch(playlistsProvider) : null;
    final libraryState = kind == null
        ? null
        : ref.watch(librarySnapshotProvider);
    final history = kind == MusicKind.track && showHistory
        ? ref.watch(listeningHistoryProvider)
        : null;
    final policy = ref.watch(providerPolicyControllerProvider);
    final canDiscover = ref.watch(playbackDiscoveryEntryProvider) != null;
    final availableOnly = _availability.contains(_category);
    final canGrid = MediaQuery.textScalerOf(context).scale(14) <= 21;
    final grid = canGrid && (_grid[_category] ?? kind != MusicKind.track);
    final options = [
      LibrarySort.addedNewest,
      LibrarySort.addedOldest,
      LibrarySort.titleAsc,
      LibrarySort.titleDesc,
      if (kind == MusicKind.track || kind == MusicKind.album) ...[
        LibrarySort.artistAsc,
        LibrarySort.artistDesc,
      ],
      if (history?.asData?.value != null) ...[
        LibrarySort.playedNewest,
        LibrarySort.playedOldest,
      ],
    ];
    final preferred = _sorts[_category];
    final sort = options.contains(preferred)
        ? preferred!
        : LibrarySort.addedNewest;
    final played = <String, DateTime>{};
    for (final event in history?.asData?.value?.events ?? const []) {
      final key = event.reference.key;
      final previous = played[key];
      if (previous == null || event.lastPlayedAt.isAfter(previous)) {
        played[key] = event.lastPlayedAt;
      }
    }

    final snapshot = libraryState?.asData?.value;
    final attachments = ref.watch(localTrackAttachmentsProvider).asData?.value ?? const <String, String>{};
    MusicItem? project(LibraryEntry entry) =>
        projectAttachedEntry(entry, policy.enabled, policy.priority, attachments);
    final rows = snapshot == null
        ? <LibraryBrowseRow>[]
        : browseLibrary(
                snapshot,
                kind: kind,
                query: query,
                sort: sort,
                played: played,
              )
              .where(
                (row) =>
                    !availableOnly ||
                    project(row.entry) != null,
              )
              .toList();
    final displayed = _interacting ? deferLibraryOrder(_previous, rows) : rows;
    if (_interacting) _pending = true;
    _previous = displayed;
    _anchor.capture((_category, sort, query, availableOnly, grid));

    final tracks = <MusicItem>[];
    final trackIndices = <int, int>{};
    if (kind == MusicKind.track) {
      for (final row in displayed) {
        final item = project(row.entry);
        if (item == null) continue;
        trackIndices[row.entry.id] = tracks.length;
        tracks.add(item);
      }
    }
    final canPlay = tracks.any(
      (item) =>
          selectPlaybackSource(item, policy) != null ||
          (canDiscover && canDiscoverPlayback(item, policy)),
    );
    void playAll({bool shuffle = false}) => ref
        .read(playbackControllerProvider.notifier)
        .playAll(tracks, context: label, shuffle: shuffle);

    final terms = sortText(
      query,
    ).split(RegExp(r'\s+')).where((term) => term.isNotEmpty);
    final playlists =
        (playlistState?.asData?.value?.playlists ?? const [])
            .where((playlist) => terms.every(sortText(playlist.name).contains))
            .toList()
          ..sort((a, b) {
            final value = switch (sort) {
              LibrarySort.titleAsc => sortText(
                a.name,
              ).compareTo(sortText(b.name)),
              LibrarySort.titleDesc => sortText(
                b.name,
              ).compareTo(sortText(a.name)),
              LibrarySort.addedOldest => a.createdAt.compareTo(b.createdAt),
              _ => b.createdAt.compareTo(a.createdAt),
            };
            return value == 0 ? a.id.compareTo(b.id) : value;
          });
    final ids = kind == null
        ? playlists.map((p) => p.id).toList()
        : displayed.map((row) => row.entry.id).toList();
    final indices = {for (final (i, id) in ids.indexed) ValueKey(id): i};
    final delegate = SliverChildBuilderDelegate(
      (context, i) {
        if (kind == null) {
          final playlist = playlists[i];
          return CatalogAnchorRow(
            key: ValueKey(playlist.id),
            anchor: _anchor,
            section: _category,
            identity: playlist.id,
            aliases: const {},
            child: PlaylistCollectionTile(playlist: playlist, grid: grid),
          );
        }
        final row = displayed[i];
        final item = project(row.entry);
        final index = trackIndices[row.entry.id];
        return CatalogAnchorRow(
          key: ValueKey(row.entry.id),
          anchor: _anchor,
          section: kind,
          identity: row.entry.id,
          aliases: row.entry.referenceKeys,
          child: _LibraryTile(
            entry: row.entry,
            item: item,
            cover: snapshot?.coverFor(row.entry),
            grid: grid,
            onPlay: index == null
                ? null
                : () => ref
                      .read(playbackControllerProvider.notifier)
                      .playCollection(tracks, index, context: label),
          ),
        );
      },
      childCount: ids.length,
      findChildIndexCallback: (key) => indices[key],
    );
    final status = kind == null ? playlistState : libraryState;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1120),
            child: PageStorage(
              bucket: _pages,
              child: SortInteraction(
                key: ValueKey(_category),
                onActivity: (active) {
                  if (!mounted) return;
                  _interacting = active;
                  if (!active && _pending) setState(() => _pending = false);
                },
                child: CustomScrollView(
                  key: PageStorageKey(_category),
                  controller: _scrolls[_category],
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  slivers: [
                    SliverAppBar(
                      floating: true,
                      primary: false,
                      title: Text(
                        l.libraryTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      actions: [
                        const DownloadManagerButton(),
                        IconButton(
                          tooltip: l.offlineStorageTitle,
                          icon: const Icon(AppIcons.database),
                          onPressed: () => openOfflineStorageManager(context),
                        ),
                        IconButton(
                          tooltip: _searchOpen
                              ? l.clearSearch
                              : l.librarySearch,
                          icon: Icon(
                            _searchOpen ? AppIcons.x : AppIcons.search,
                          ),
                          onPressed: _toggleSearch,
                        ),
                        if (showHistory)
                          IconButton(
                            tooltip: l.listeningHistory,
                            icon: const Icon(AppIcons.history),
                            onPressed: () =>
                                openAppPage(context, AppPage.listeningHistory),
                          ),
                        if (showPlaylists)
                          IconButton(
                            tooltip: l.playlistCreate,
                            icon: const Icon(AppIcons.collection),
                            onPressed:
                                _creating ||
                                    playlistState?.asData?.value == null
                                ? null
                                : _createPlaylist,
                          ),
                        const QueueButton(),
                      ],
                    ),
                    PinnedHeaderSliver(
                      child: Material(
                        color: Theme.of(context).scaffoldBackgroundColor,
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsetsDirectional.fromSTEB(
                            16,
                            4,
                            16,
                            4,
                          ),
                          child: Row(
                            children: [
                              for (final category in _Category.values)
                                if (category != _Category.playlists ||
                                    showPlaylists)
                                  Padding(
                                    padding: const EdgeInsetsDirectional.only(
                                      end: 8,
                                    ),
                                    child: ChoiceChip(
                                      label: Text(
                                        category.label(l),
                                        style: Theme.of(
                                          context,
                                        ).textTheme.bodyMedium,
                                      ),
                                      side: BorderSide.none,
                                      showCheckmark: false,
                                      selected: _category == category,
                                      onSelected: (_) => _select(category),
                                    ),
                                  ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if ((kind == MusicKind.track || kind == null) &&
                        (canImport || showPlaylists))
                      SliverToBoxAdapter(
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: Padding(
                            padding: const EdgeInsetsDirectional.fromSTEB(12, 4, 12, 0),
                            child: Wrap(
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                TextButton.icon(
                                  key: const Key('library-add-track-link'),
                                  onPressed: () => showAddTrackByLink(context, ref),
                                  icon: const Icon(AppIcons.link),
                                  label: Text(l.trackLinkAdd),
                                ),
                                const AddLocalTrackButton(),
                              ],
                            ),
                          ),
                        ),
                      ),
                    if (_searchOpen || query.isNotEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsetsDirectional.fromSTEB(
                            16,
                            8,
                            16,
                            8,
                          ),
                          child: TextField(
                            controller: _search,
                            focusNode: _searchFocus,
                            onChanged: (value) =>
                                _change(() => _queries[_category] = value),
                            onTapOutside: (_) => _searchFocus.unfocus(),
                            decoration: InputDecoration(
                              prefixIcon: const Icon(AppIcons.search),
                              hintText: kind == null
                                  ? l.collectionSearchPlaylists
                                  : l.librarySearch,
                            ),
                          ),
                        ),
                      ),
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsetsDirectional.fromSTEB(
                          16,
                          4,
                          16,
                          4,
                        ),
                        child: Wrap(
                          spacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (kind == MusicKind.track && ids.isNotEmpty) ...[
                              FilledButton.tonalIcon(
                                onPressed: canPlay ? playAll : null,
                                icon: const Icon(AppIcons.play, size: 16),
                                label: Text(l.collectionPlayAll),
                              ),
                              IconButton(
                                tooltip: l.collectionShuffle,
                                icon: const Icon(AppIcons.shuffle),
                                onPressed: canPlay && tracks.length > 1
                                    ? () => playAll(shuffle: true)
                                    : null,
                              ),
                              Text(
                                l.playlistTrackCount(ids.length),
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                            PopupMenuButton<LibrarySort>(
                              tooltip: l.sortBy(librarySortLabel(l, sort)),
                              initialValue: sort,
                              icon: const Icon(AppIcons.sortAscending),
                              onSelected: (next) =>
                                  _change(() => _sorts[_category] = next),
                              itemBuilder: (_) => [
                                for (final option in options)
                                  CheckedPopupMenuItem(
                                    value: option,
                                    checked: option == sort,
                                    child: Text(librarySortLabel(l, option)),
                                  ),
                              ],
                            ),
                            if (canGrid)
                              IconButton(
                                tooltip: grid
                                    ? l.collectionListView
                                    : l.collectionGridView,
                                icon: Icon(
                                  grid ? AppIcons.list : AppIcons.grid,
                                ),
                                onPressed: () =>
                                    _change(() => _grid[_category] = !grid),
                              ),
                            if (kind != null &&
                                (availableOnly ||
                                    displayed.any(
                                      (row) =>
                                          row.entry.project(
                                            policy.enabled,
                                            priority: policy.priority,
                                          ) ==
                                          null,
                                    )))
                              IconButton(
                                tooltip: l.libraryAvailableOnly,
                                icon: const Icon(AppIcons.filter),
                                selectedIcon: Icon(
                                  AppIcons.filter,
                                  color: Theme.of(context).colorScheme.primary,
                                ),
                                isSelected: availableOnly,
                                onPressed: () => _change(() {
                                  if (availableOnly) {
                                    _availability.remove(_category);
                                  } else {
                                    _availability.add(_category);
                                  }
                                }),
                              ),
                            if (history?.hasError == true)
                              TextButton(
                                onPressed: () =>
                                    ref.invalidate(listeningHistoryProvider),
                                child: Text(l.libraryLastPlayedUnavailable),
                              ),
                          ],
                        ),
                      ),
                    ),
                    if (status?.hasError == true)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(
                          child: TextButton(
                            onPressed: () {
                              if (kind == null) {
                                ref.invalidate(playlistsProvider);
                              } else {
                                ref.invalidate(librarySnapshotProvider);
                              }
                            },
                            child: Text(l.libraryLoadFailedRetry),
                          ),
                        ),
                      )
                    else if (status?.isLoading == true && !status!.hasValue)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(
                          child: CircularProgressIndicator(
                            semanticsLabel: l.libraryLoading,
                          ),
                        ),
                      )
                    else if (ids.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              query.trim().isNotEmpty || availableOnly
                                  ? l.sortNoLocalMatches
                                  : kind == null
                                  ? l.playlistEmpty
                                  : l.libraryEmpty,
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ),
                      )
                    else
                      SliverPadding(
                        padding: const EdgeInsetsDirectional.fromSTEB(
                          16,
                          4,
                          16,
                          20,
                        ),
                        sliver: grid
                            ? CollectionGrid(delegate: delegate)
                            : SliverList(delegate: delegate),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LibraryTile extends ConsumerStatefulWidget {
  const _LibraryTile({
    required this.entry,
    required this.item,
    required this.cover,
    required this.grid,
    this.onPlay,
  });

  final LibraryEntry entry;
  final MusicItem? item;
  final CustomCover? cover;
  final bool grid;
  final VoidCallback? onPlay;

  @override
  ConsumerState<_LibraryTile> createState() => _LibraryTileState();
}

class _LibraryTileState extends ConsumerState<_LibraryTile> {
  final _menu = GlobalKey<ContextActionsButtonState>();

  Future<void> _edit({bool remove = false, bool restore = false}) async {
    final entry = widget.entry;
    final l = AppLocalizations.of(context)!;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (ref.read(libraryEditorProvider)) return;
    try {
      if (remove) {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: Text(
              entry.reference.kind == MusicKind.artist
                  ? l.libraryUnfollowArtist
                  : l.libraryRemoveSavedConfirm,
            ),
            content: Text(entry.name),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: Text(l.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: Text(l.confirm),
              ),
            ],
          ),
        );
        if (confirmed != true || !mounted) return;
        await ref.read(libraryEditorProvider.notifier).remove(entry);
        if (messenger?.mounted == true) {
          messenger!.showSnackBar(
            SnackBar(content: Text(l.collectionRemovedFromLibrary)),
          );
        }
      } else {
        final png = restore ? null : await pickCustomCover();
        if (!mounted || (!restore && png == null)) return;
        await ref.read(libraryEditorProvider.notifier).setCover(entry, png);
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(SnackBar(content: Text(l.libraryWriteFailed)));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final item = widget.item;
    final entry = widget.entry;
    final kind = entry.reference.kind;
    final policy = ref.watch(providerPolicyControllerProvider);
    final playable =
        item != null &&
        kind == MusicKind.track &&
        (selectPlaybackSource(item, policy) != null ||
            (ref.watch(playbackDiscoveryEntryProvider) != null &&
                canDiscoverPlayback(item, policy)));
    final (current, playing) = kind == MusicKind.track && item != null
        ? ref.watch(
            playbackControllerProvider.select((view) {
              final same =
                  matchesPlaybackRow(item, view.request) &&
                  view.phase != PlaybackPhase.failed &&
                  view.phase != PlaybackPhase.idle;
              return (same, same && view.snapshot.playing);
            }),
          )
        : (false, false);
    final editable =
        ref.watch(libraryRepositoryProvider) is LibraryEditingRepository;
    final busy =
        ref.watch(libraryEditorProvider) ||
        ref.watch(savedItemsControllerProvider);
    final remove = editable && !busy
        ? ItemMenuAction(
            switch (kind) {
              MusicKind.track => l.libraryRemoveSaved,
              MusicKind.album => l.libraryUnsaveAlbum,
              MusicKind.artist => l.libraryUnfollowArtist,
            },
            AppIcons.trash,
            () => _edit(remove: true),
            destructive: true,
          )
        : null;
    Widget artwork(double size) {
      final fallback = item == null
          ? CollectionArtworkPlaceholder(size: size, icon: kindIcon(kind))
          : item.links.containsKey(localTrackProvider)
          ? PersonalArtwork(access: ref.watch(artworkAccessProvider), item: item, size: size)
          : _ProviderThumbnail(item: item, size: size);
      final cover = widget.cover;
      final art = cover == null
          ? fallback
          : PersonalCoverImage(
              cover: cover,
              fallback: fallback,
              size: size,
              radius: BrandRadius.control,
            );
      return kind == MusicKind.artist
          ? ClipOval(child: art)
          : ClipRRect(
              borderRadius: BorderRadius.circular(BrandRadius.control),
              child: art,
            );
    }

    final subtitle = item == null
        ? l.librarySavedUnavailable
        : kind == MusicKind.artist
        ? ''
        : [
            ...entry.artists,
            if (item.links.containsKey(localTrackProvider) && entry.reference.provider != localTrackProvider)
              l.attachedLocalAudio,
          ].join(' · ');
    return CollectionTile(
      title: entry.name,
      subtitle: subtitle,
      artwork: artwork,
      grid: widget.grid,
      current: current,
      playing: playing,
      onMenu: () => _menu.currentState?.open(),
      onTap: playable
          ? widget.onPlay
          : item == null || kind == MusicKind.track
          ? null
          : () => showDetail(context, item),
      actions: item != null
          ? ItemActions(
              item: item,
              menuKey: _menu,
              onPlay: widget.onPlay,
              origin: ItemActionOrigin.library,
              remove: remove,
            )
          : ContextActionsButton(
              key: _menu,
              title: entry.name,
              subtitle: subtitle,
              artwork: artwork(48),
              actions: [
                if (editable && !busy && kind != MusicKind.artist) ...[
                  ItemMenuAction(
                    l.contextChangeArtwork,
                    AppIcons.image,
                    () => _edit(),
                  ),
                  if (widget.cover != null)
                    ItemMenuAction(
                      l.contextRestoreArtwork,
                      AppIcons.arrowCounterClockwise,
                      () => _edit(restore: true),
                    ),
                ],
                ?remove,
              ],
            ),
    );
  }
}

class _ProviderThumbnail extends ConsumerWidget {
  const _ProviderThumbnail({required this.item, required this.size});
  final MusicItem item;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      Artwork(access: ref.watch(artworkAccessProvider), item: item, size: size);
}
