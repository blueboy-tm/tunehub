import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../shared/domain/catalog_sort.dart';
import '../../../shared/theme/app_icons.dart';
import '../../../shared/widgets/collection_tile.dart';
import '../../../shared/widgets/context_actions.dart';
import '../../../shared/widgets/item_actions.dart';
import '../../artwork/application/artwork_access.dart';
import '../../playback/application/music_queue.dart';
import '../../playback/application/playback_controller.dart';
import '../../playback/application/playback_discovery.dart';
import '../../playback/application/playback_selection.dart';
import '../../playback/domain/playback_backend.dart';
import '../../settings/application/provider_policy_controller.dart';
import '../application/playlists_controller.dart';
import '../application/local_track_attachments.dart';
import '../domain/local_track_attachment.dart';
import '../domain/local_track_reference.dart';
import '../data/custom_cover_import.dart';
import '../domain/personal_playlist.dart';
import 'add_track_by_link.dart';
import 'add_local_track.dart';
import 'personal_artwork.dart';
import 'playlist_actions.dart';
import 'playlist_cover.dart';

export 'playlist_cover.dart' show PlaylistCover;

class PlaylistsPage extends ConsumerWidget {
  const PlaylistsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final state = ref.watch(playlistsProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(l.playlists),
        actions: [
          IconButton(
            tooltip: l.playlistCreate,
            icon: const Icon(AppIcons.collection),
            onPressed: state.asData?.value == null
                ? null
                : () async {
                    final name = await playlistNameDialog(context);
                    if (name == null || !context.mounted) return;
                    await playlistWrite(context, () async {
                      await ref.read(playlistsControllerProvider).create(name);
                    });
                  },
          ),
        ],
      ),
      body: SafeArea(
        child: state.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, _) => Center(
            child: TextButton(
              onPressed: () => ref.invalidate(playlistsProvider),
              child: Text(l.libraryLoadFailedRetry),
            ),
          ),
          data: (data) => data == null || data.playlists.isEmpty
              ? Center(child: Text(l.playlistEmpty))
              : ListView.builder(
                  itemCount: data.playlists.length,
                  itemBuilder: (_, index) {
                    final playlist = data.playlists[index];
                    return PlaylistCollectionTile(
                      key: ValueKey(playlist.id),
                      playlist: playlist,
                    );
                  },
                ),
        ),
      ),
    );
  }
}

/// The queue uses the same ordered projection as the listening screen.
class _PlaylistPlayback {
  _PlaylistPlayback(
    List<PlaylistTrack> slots,
    Set<String> enabled,
    List<String> priority,
    TrackAttachments attachments,
  ) {
    for (final slot in slots) {
      final item = projectAttachedEntry(slot.entry, enabled, priority, attachments);
      if (item == null) continue;
      indices[slot.id] = items.length;
      items.add(item);
      ids.add(slot.id);
    }
  }

  final indices = <int, int>{};
  final items = <MusicItem>[];
  final ids = <int>[];
}

class PlaylistCollectionTile extends ConsumerStatefulWidget {
  const PlaylistCollectionTile({
    super.key,
    required this.playlist,
    this.grid = false,
  });
  final PersonalPlaylist playlist;
  final bool grid;

  @override
  ConsumerState<PlaylistCollectionTile> createState() =>
      _PlaylistCollectionTileState();
}

class _PlaylistCollectionTileState
    extends ConsumerState<PlaylistCollectionTile> {
  final _menu = GlobalKey<ContextActionsButtonState>();
  bool _busy = false;

  void _open({bool edit = false}) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            PlaylistPage(id: widget.playlist.id, startEditing: edit),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.playlist;
    final l = AppLocalizations.of(context)!;
    final policy = ref.watch(providerPolicyControllerProvider);
    final attachments = ref.watch(localTrackAttachmentsProvider).asData?.value ?? const <String, String>{};
    final discover = ref.watch(playbackDiscoveryEntryProvider) != null;
    final canPlay = p.tracks.any((slot) {
      final item = projectAttachedEntry(slot.entry, policy.enabled, policy.priority, attachments);
      return item != null &&
          (selectPlaybackSource(item, policy) != null ||
              (discover && canDiscoverPlayback(item, policy)));
    });
    void play({bool shuffle = false}) {
      final projection = _PlaylistPlayback(
        p.tracks,
        policy.enabled,
        policy.priority,
        attachments,
      );
      ref
          .read(playbackControllerProvider.notifier)
          .playAll(
            projection.items,
            context: p.name,
            shuffle: shuffle,
            playlistId: p.id,
            slotIds: projection.ids,
          );
    }

    final count = l.playlistTrackCount(p.tracks.length);
    final store = ref.read(playlistsControllerProvider);
    Future<void> manage(Future<void> Function() work) async {
      if (_busy || !mounted) return;
      setState(() => _busy = true);
      try {
        await playlistWrite(context, work);
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    }

    return CollectionTile(
      title: p.name,
      subtitle: count,
      grid: widget.grid,
      artwork: (size) => PlaylistCover(playlist: p, size: size),
      onTap: _open,
      onMenu: () => _menu.currentState?.open(),
      actions: ContextActionsButton(
        key: _menu,
        title: p.name,
        subtitle: count,
        artwork: PlaylistCover(playlist: p),
        actions: [
          if (canPlay) ItemMenuAction(l.play, AppIcons.play, play),
          if (canPlay && p.tracks.length > 1)
            ItemMenuAction(
              l.collectionShuffle,
              AppIcons.shuffle,
              () => play(shuffle: true),
            ),
          ItemMenuAction(
            l.collectionAddTracks,
            AppIcons.collection,
            () => showAddSavedTracks(context, p.id),
          ),
          ItemMenuAction(
            l.collectionEdit,
            AppIcons.edit,
            () => _open(edit: true),
          ),
          if (!_busy) ..._managementActions(context, p, store, manage),
        ],
      ),
    );
  }
}

Future<bool> _confirm(BuildContext context, String title) async {
  final l = AppLocalizations.of(context)!;
  return await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(title),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(l.playlistCancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(l.playlistDelete),
            ),
          ],
        ),
      ) ??
      false;
}

List<ItemMenuAction> _managementActions(
  BuildContext context,
  PersonalPlaylist playlist,
  PlaylistsController store,
  Future<void> Function(Future<void> Function()) run, {
  VoidCallback? onDelete,
  bool editing = false,
}) {
  final l = AppLocalizations.of(context)!;
  final appearance = [
    ItemMenuAction(l.playlistRename, AppIcons.edit, () async {
      final name = await playlistNameDialog(context, initial: playlist.name);
      if (name != null && context.mounted) {
        await run(() => store.rename(playlist.id, name));
      }
    }),
    ItemMenuAction(
      l.contextChangeArtwork,
      AppIcons.image,
      () => run(() async {
        final bytes = await pickCustomCover();
        if (bytes != null && context.mounted) {
          await store.setCover(playlist.id, bytes);
        }
      }),
    ),
    if (playlist.cover != null)
      ItemMenuAction(
        l.contextRestoreArtwork,
        AppIcons.arrowCounterClockwise,
        () => run(() => store.setCover(playlist.id, null)),
      ),
  ];
  return [
    if (editing)
      ...appearance
    else
      ItemMenuAction.group(l.contextMore, AppIcons.dotsThree, appearance),
    ItemMenuAction(l.playlistDelete, AppIcons.trash, () async {
      if (!await _confirm(context, l.playlistDeleteConfirm) ||
          !context.mounted) {
        return;
      }
      await run(() async {
        await store.delete(playlist.id);
        onDelete?.call();
      });
    }, destructive: true),
  ];
}

class PlaylistPage extends ConsumerStatefulWidget {
  const PlaylistPage({super.key, required this.id, this.startEditing = false});
  final int id;
  final bool startEditing;

  @override
  ConsumerState<PlaylistPage> createState() => _PlaylistPageState();
}

class _PlaylistPageState extends ConsumerState<PlaylistPage> {
  final _search = TextEditingController();
  final _focus = FocusNode();
  bool _busy = false, _searchOpen = false;
  late bool _editing = widget.startEditing;

  @override
  void dispose() {
    _search.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() work) async {
    if (!mounted || _busy) return;
    setState(() => _busy = true);
    try {
      await playlistWrite(context, work);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final state = ref.watch(playlistsProvider);
    final policy = ref.watch(providerPolicyControllerProvider);
    final attachments = ref.watch(localTrackAttachmentsProvider).asData?.value ?? const <String, String>{};
    final discover = ref.watch(playbackDiscoveryEntryProvider) != null;
    final p = state.asData?.value?.find(widget.id);
    final store = ref.read(playlistsControllerProvider);
    final theme = Theme.of(context);
    final terms = sortText(
      _search.text,
    ).split(RegExp(r'\s+')).where((term) => term.isNotEmpty);
    final slots = (p?.tracks ?? const <PlaylistTrack>[])
        .where(
          (slot) =>
              _editing ||
              terms.every(
                sortText(
                  [slot.entry.name, ...slot.entry.artists].join(' '),
                ).contains,
              ),
        )
        .toList();
    final projected = _PlaylistPlayback(slots, policy.enabled, policy.priority, attachments);
    final count = l.playlistTrackCount(p?.tracks.length ?? 0);
    bool eligible(MusicItem item) =>
        selectPlaybackSource(item, policy) != null ||
        (discover && canDiscoverPlayback(item, policy));
    final canPlay = projected.items.any(eligible);
    final playback = ref.read(playbackControllerProvider.notifier);
    void playAll({bool shuffle = false}) => playback.playAll(
      projected.items,
      context: p?.name,
      shuffle: shuffle,
      playlistId: widget.id,
      slotIds: projected.ids,
    );
    final activeSlot = ref.watch(
      musicQueueProvider.select((queue) => queue.current?.playlistSlot),
    );
    final rowIndices = {
      for (final (index, slot) in slots.indexed) ValueKey(slot.id): index,
    };
    Future<void> remove(PlaylistTrack slot) async {
      if (await _confirm(context, l.playlistRemoveTrackConfirm) && mounted) {
        await _run(() => store.removeTrack(widget.id, slot.id));
      }
    }

    Widget row(BuildContext context, int index) {
      final slot = slots[index];
      final playIndex = projected.indices[slot.id];
      final item = playIndex == null ? null : projected.items[playIndex];
      return _PlaylistTrackRow(
        key: ValueKey(slot.id),
        slot: slot,
        item: item,
        activeOccurrence:
            activeSlot == (playlistId: widget.id, slotId: slot.id),
        editing: _editing,
        busy: _busy,
        index: index,
        onPlay: item != null && eligible(item)
            ? () => playback.playCollection(
                projected.items,
                playIndex!,
                context: p?.name,
                playlistId: widget.id,
                slotIds: projected.ids,
              )
            : null,
        onRemove: () => remove(slot),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(_editing ? l.collectionEdit : l.playlists),
        actions: [
          if (p != null && !_editing)
            IconButton(
              tooltip: l.collectionSearchPlaylist,
              icon: const Icon(AppIcons.search),
              onPressed: () {
                setState(() {
                  _searchOpen = !_searchOpen;
                  if (!_searchOpen) _search.clear();
                });
                if (_searchOpen) _focus.requestFocus();
              },
            ),
          if (p != null && !_editing)
            IconButton(
              tooltip: l.trackLinkAdd,
              icon: const Icon(AppIcons.link),
              onPressed: _busy ? null : () => showAddTrackByLink(
                context, ref, initialPlaylistId: p.id,
              ),
            ),
          if (p != null && !_editing)
            AddLocalTrackButton(initialPlaylistId: p.id, iconOnly: true),
          if (p != null && _editing)
            TextButton(
              onPressed: _busy ? null : () => setState(() => _editing = false),
              child: Text(l.collectionDone),
            ),
          if (p != null && !_busy)
            ContextActionsButton(
              title: p.name,
              subtitle: count,
              artwork: PlaylistCover(playlist: p),
              actions: [
                if (!_editing)
                  ItemMenuAction(
                    l.collectionEdit,
                    AppIcons.edit,
                    () => setState(() {
                      _focus.unfocus();
                      _editing = true;
                    }),
                  ),
                ..._managementActions(
                  context,
                  p,
                  store,
                  _run,
                  editing: _editing,
                  onDelete: () {
                    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
                      Navigator.of(context).pop();
                    }
                  },
                ),
              ],
            ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: state.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (_, _) => Center(
                child: TextButton(
                  onPressed: () => ref.invalidate(playlistsProvider),
                  child: Text(l.libraryLoadFailedRetry),
                ),
              ),
              data: (_) => p == null
                  ? Center(child: Text(l.playlistUnavailable))
                  : CustomScrollView(
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      slivers: [
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: LayoutBuilder(
                              builder: (context, constraints) {
                                final stacked =
                                    constraints.maxWidth < 345 ||
                                    MediaQuery.textScalerOf(context).scale(16) >
                                        23;
                                final art = PlaylistCover(
                                  playlist: p,
                                  size: stacked
                                      ? 140
                                      : constraints.maxWidth >= 600
                                      ? 184
                                      : 140,
                                );
                                final labels = Column(
                                  crossAxisAlignment: stacked
                                      ? CrossAxisAlignment.center
                                      : CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      p.name,
                                      style: theme.textTheme.headlineMedium,
                                      textAlign: stacked
                                          ? TextAlign.center
                                          : null,
                                      maxLines: 3,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    Text(
                                      count,
                                      style: theme.textTheme.bodySmall,
                                    ),
                                    if (!_editing) ...[
                                      const SizedBox(height: 12),
                                      Wrap(
                                        alignment: stacked
                                            ? WrapAlignment.center
                                            : WrapAlignment.start,
                                        spacing: 8,
                                        children: [
                                          FilledButton.icon(
                                            onPressed: canPlay ? playAll : null,
                                            icon: const Icon(
                                              AppIcons.play,
                                              size: 18,
                                            ),
                                            label: Text(l.play),
                                          ),
                                          IconButton.filledTonal(
                                            tooltip: l.collectionShuffle,
                                            icon: const Icon(AppIcons.shuffle),
                                            onPressed:
                                                canPlay &&
                                                    projected.items.length > 1
                                                ? () => playAll(shuffle: true)
                                                : null,
                                          ),
                                          TextButton.icon(
                                            onPressed: () => showAddSavedTracks(
                                              context,
                                              p.id,
                                            ),
                                            icon: const Icon(
                                              AppIcons.collection,
                                            ),
                                            label: Text(l.collectionAddTracks),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ],
                                );
                                return stacked
                                    ? Column(
                                        children: [
                                          art,
                                          const SizedBox(height: 16),
                                          labels,
                                        ],
                                      )
                                    : Row(
                                        children: [
                                          art,
                                          const SizedBox(width: 24),
                                          Expanded(child: labels),
                                        ],
                                      );
                              },
                            ),
                          ),
                        ),
                        if (_searchOpen && !_editing)
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                              child: TextField(
                                controller: _search,
                                focusNode: _focus,
                                onChanged: (_) => setState(() {}),
                                onTapOutside: (_) => _focus.unfocus(),
                                decoration: InputDecoration(
                                  hintText: l.collectionSearchPlaylist,
                                  prefixIcon: const Icon(AppIcons.search),
                                  suffixIcon: _search.text.isEmpty
                                      ? null
                                      : IconButton(
                                          tooltip: l.clearSearch,
                                          icon: const Icon(AppIcons.x),
                                          onPressed: () =>
                                              setState(_search.clear),
                                        ),
                                ),
                              ),
                            ),
                          ),
                        if (_busy)
                          const SliverToBoxAdapter(
                            child: LinearProgressIndicator(),
                          ),
                        if (slots.isEmpty)
                          SliverFillRemaining(
                            hasScrollBody: false,
                            child: Center(
                              child: Text(
                                p.tracks.isEmpty
                                    ? l.playlistNoTracks
                                    : l.sortNoLocalMatches,
                              ),
                            ),
                          )
                        else
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                            sliver: _editing
                                ? SliverReorderableList(
                                    itemCount: slots.length,
                                    itemBuilder: row,
                                    onReorderItem: (oldIndex, newIndex) {
                                      if (_busy) return;
                                      final before = slots
                                          .map((slot) => slot.id)
                                          .toList();
                                      final order = [...before];
                                      order.insert(
                                        newIndex,
                                        order.removeAt(oldIndex),
                                      );
                                      _run(
                                        () =>
                                            store.reorder(p.id, before, order),
                                      );
                                    },
                                  )
                                : SliverList.builder(
                                    itemCount: slots.length,
                                    itemBuilder: row,
                                    findChildIndexCallback: (key) =>
                                        rowIndices[key],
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
}

class _PlaylistTrackRow extends ConsumerStatefulWidget {
  const _PlaylistTrackRow({
    super.key,
    required this.slot,
    required this.item,
    required this.activeOccurrence,
    required this.editing,
    required this.busy,
    required this.index,
    required this.onRemove,
    this.onPlay,
  });

  final PlaylistTrack slot;
  final MusicItem? item;
  final bool activeOccurrence, editing, busy;
  final int index;
  final VoidCallback? onPlay;
  final VoidCallback onRemove;

  @override
  ConsumerState<_PlaylistTrackRow> createState() => _PlaylistTrackRowState();
}

class _PlaylistTrackRowState extends ConsumerState<_PlaylistTrackRow> {
  final _menu = GlobalKey<ContextActionsButtonState>();

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final item = widget.item;
    final entry = widget.slot.entry;
    final (current, playing) = widget.activeOccurrence && item != null
        ? ref.watch(
            playbackControllerProvider.select((view) {
              final exact =
                  matchesPlaybackRow(item, view.request) &&
                  view.phase != PlaybackPhase.failed &&
                  view.phase != PlaybackPhase.idle;
              return (exact, exact && view.snapshot.playing);
            }),
          )
        : (false, false);
    final subtitle = item == null
        ? l.playlistTrackUnavailable
        : [
            ...entry.artists,
            if (item.links.containsKey(localTrackProvider) && entry.reference.provider != localTrackProvider)
              l.attachedLocalAudio,
          ].join(' · ');
    Widget art(double size) => item == null
        ? CollectionArtworkPlaceholder(size: size, icon: AppIcons.musicNote)
        : PersonalArtwork(
            access: ref.watch(artworkAccessProvider),
            item: item,
            size: size,
          );
    final remove = ItemMenuAction(
      l.playlistRemoveTrack,
      AppIcons.trash,
      widget.busy ? null : widget.onRemove,
      destructive: true,
    );
    return CollectionTile(
      title: entry.name,
      subtitle: subtitle,
      artwork: art,
      current: current,
      playing: playing,
      onTap: widget.editing ? null : widget.onPlay,
      onMenu: widget.editing ? null : () => _menu.currentState?.open(),
      actions: widget.editing
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: l.playlistRemoveTrack,
                  icon: const Icon(AppIcons.minusCircle),
                  onPressed: remove.invoke,
                ),
                ReorderableDragStartListener(
                  index: widget.index,
                  enabled: !widget.busy,
                  child: const SizedBox.square(
                    dimension: 48,
                    child: Icon(AppIcons.dragHandle),
                  ),
                ),
              ],
            )
          : item == null
          ? ContextActionsButton(
              key: _menu,
              title: entry.name,
              subtitle: subtitle,
              artwork: art(48),
              actions: [remove],
            )
          : ItemActions(
              item: item,
              menuKey: _menu,
              origin: ItemActionOrigin.playlist,
              onPlay: widget.onPlay,
              remove: remove,
            ),
    );
  }
}
