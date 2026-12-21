import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';

import '../../../core/provider_policy/provider_selection.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../shared/domain/catalog_sort.dart';
import '../../../shared/theme/app_icons.dart';
import '../../artwork/application/artwork_access.dart';
import '../../settings/application/provider_policy_controller.dart';
import '../application/playlists_controller.dart';
import '../application/saved_items_controller.dart';
import '../domain/library_entry.dart';
import 'personal_artwork.dart';
import 'playlist_actions.dart';
import 'playlist_cover.dart';
import 'saved_item_action.dart';

Future<void> openAddToCollection(
  BuildContext context,
  WidgetRef ref,
  MusicItem item, {
  String? preferredProvider,
  int? initialPlaylistId,
  bool showResolvedSources = false,
  Uint8List? previewCover,
  Future<void> Function()? prepareSave,
}) async {
  final expected = savedItemReference(
    item,
    ref.read(providerPolicyControllerProvider),
    preferredProvider: preferredProvider,
  );
  if (expected == null || item.kind != MusicKind.track) return;
  final saved = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: const BoxConstraints(maxWidth: 520),
    showDragHandle: false,
    enableDrag: false,
    isDismissible: false,
    builder: (_) => FractionallySizedBox(
      heightFactor: .86,
      child: _CollectionSheet(
        item: item,
        expected: expected,
        preferredProvider: preferredProvider,
        initialPlaylistId: initialPlaylistId,
        showResolvedSources: showResolvedSources,
        previewCover: previewCover,
        prepareSave: prepareSave,
      ),
    ),
  );
  if (saved == true && context.mounted) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(AppLocalizations.of(context)!.collectionSaved)),
    );
  }
}

class AddToCollectionButton extends ConsumerWidget {
  const AddToCollectionButton({
    super.key,
    required this.item,
    this.preferredProvider,
  });
  final MusicItem item;
  final String? preferredProvider;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final action = watchSavedItemAction(
      ref,
      item,
      preferredProvider: preferredProvider,
    );
    final playlist = ref.watch(playlistRepositoryProvider) != null;
    if (item.kind != MusicKind.track || (action == null && !playlist)) {
      return const SizedBox.shrink();
    }
    final reference = savedItemReference(
      item,
      ref.watch(providerPolicyControllerProvider),
      preferredProvider: preferredProvider,
    );
    return IconButton(
      tooltip: AppLocalizations.of(context)!.collectionAdd,
      icon: Icon(
        action?.phase == SavedItemPhase.saved
            ? AppIcons.checkCircle
            : AppIcons.collection,
      ),
      onPressed: reference == null
          ? null
          : () => openAddToCollection(
              context,
              ref,
              item,
              preferredProvider: preferredProvider,
            ),
    );
  }
}

class _CollectionSheet extends ConsumerStatefulWidget {
  const _CollectionSheet({
    required this.item,
    required this.expected,
    this.preferredProvider,
    this.initialPlaylistId,
    required this.showResolvedSources,
    this.previewCover,
    this.prepareSave,
  });
  final MusicItem item;
  final LibraryReference expected;
  final int? initialPlaylistId;
  final bool showResolvedSources;
  final Uint8List? previewCover;
  final Future<void> Function()? prepareSave;
  final String? preferredProvider;

  @override
  ConsumerState<_CollectionSheet> createState() => _CollectionSheetState();
}

class _CollectionSheetState extends ConsumerState<_CollectionSheet> {
  bool _prepared = false;
  bool _library = false,
      _busy = false,
      _libraryWritten = false,
      _failed = false;
  final _chosen = <int, bool>{};
  final _written = <int>{};
  String _query = '';

  @override
  void initState() {
    super.initState();
    final id = widget.initialPlaylistId;
    if (id == null) return;
    final playlist = ref.read(playlistsProvider).asData?.value?.find(id);
    if (playlist != null && !playlist.tracks.any(
      (track) => track.entry.referenceKeys.contains(widget.expected.key),
    )) {
      _chosen[id] = false;
    }
  }

  Future<void> _save(bool saveTrack) async {
    if (_busy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      if (!_prepared) {
        await widget.prepareSave?.call();
        _prepared = true;
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _failed = true;
        });
      }
      return;
    }
    if (!mounted) return;
    var failed = false;
    if (saveTrack) {
      try {
        if (ref.read(savedItemsControllerProvider)) {
          throw StateError('Library write busy');
        }
        await ref
            .read(savedItemsControllerProvider.notifier)
            .setSaved(
              widget.item,
              widget.expected,
              saved: true,
              preferredProvider: widget.preferredProvider,
            );
        _libraryWritten = true;
      } catch (_) {
        failed = true;
      }
    }
    for (final choice in _chosen.entries.toList()) {
      if (!mounted) return;
      if (_written.contains(choice.key)) continue;
      try {
        await ref
            .read(playlistsControllerProvider)
            .addTrack(
              choice.key,
              widget.item,
              widget.expected,
              preferredProvider: widget.preferredProvider,
              allowDuplicate: choice.value,
            );
        _written.add(choice.key);
      } catch (_) {
        failed = true;
      }
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _failed = failed;
    });
    if (!failed) Navigator.of(context).pop(true);
  }

  Future<void> _create() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final name = await playlistNameDialog(context);
      if (!mounted || name == null) return;
      await playlistWrite(context, () async {
        final id = await ref.read(playlistsControllerProvider).create(name);
        if (mounted) setState(() => _chosen[id] = false);
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final action = watchSavedItemAction(
      ref,
      widget.item,
      preferredProvider: widget.preferredProvider,
    );
    final saved = action?.phase == SavedItemPhase.saved || _libraryWritten;
    final playlistsEnabled = ref.watch(playlistRepositoryProvider) != null;
    final playlists = playlistsEnabled ? ref.watch(playlistsProvider) : null;
    final saveTrack = _library && !saved;
    final count =
        (saveTrack ? 1 : 0) +
        _chosen.keys.where((id) => !_written.contains(id)).length;
    return PopScope(
      canPop: !_busy,
      child: SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            16,
            0,
            16,
            12 + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: CustomScrollView(
                  slivers: [
                    SliverList.list(
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                l.collectionAdd,
                                style: theme.textTheme.titleLarge,
                              ),
                            ),
                            IconButton(
                              tooltip: MaterialLocalizations.of(
                                context,
                              ).closeButtonTooltip,
                              icon: const Icon(AppIcons.x),
                              onPressed: _busy
                                  ? null
                                  : () => Navigator.of(context).pop(),
                            ),
                          ],
                        ),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: widget.previewCover != null
                              ? Image.memory(widget.previewCover!, width: 48, height: 48, fit: BoxFit.cover)
                              : PersonalArtwork(
                            access: ref.watch(artworkAccessProvider),
                            item: widget.item,
                            size: 48,
                            preferredProvider: widget.preferredProvider,
                          ),
                          title: Text(
                            widget.item.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            [
                              if (widget.item.artists.isNotEmpty)
                                widget.item.artists.join(', '),
                              if (widget.showResolvedSources)
                                widget.item.links.keys
                                    .map((key) => providerNames[key] ?? key)
                                    .join(' · '),
                            ].join('\n'),
                            maxLines: widget.showResolvedSources ? 3 : 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (action != null)
                          CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            secondary: const Icon(AppIcons.musicNote),
                            title: Text(l.collectionSavedTracks),
                            subtitle: saved
                                ? Text(l.collectionAlreadySaved)
                                : action.phase == SavedItemPhase.unsaved
                                ? null
                                : Text(action.label(l, MusicKind.track)),
                            value: saved || _library,
                            onChanged:
                                _busy ||
                                    saved ||
                                    action.phase != SavedItemPhase.unsaved ||
                                    action.busy
                                ? null
                                : (v) => setState(() => _library = v ?? false),
                          ),
                        if (action?.phase == SavedItemPhase.error)
                          TextButton(
                            onPressed: () => performSavedItemAction(
                              context,
                              ref,
                              widget.item,
                              action!,
                            ),
                            child: Text(l.retry),
                          ),
                        if (playlistsEnabled) ...[
                          const Divider(),
                          Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                l.playlists,
                                style: theme.textTheme.titleMedium,
                              ),
                              TextButton.icon(
                                onPressed:
                                    _busy || playlists?.asData?.value == null
                                    ? null
                                    : _create,
                                icon: const Icon(AppIcons.collection),
                                label: Text(l.playlistCreate),
                              ),
                            ],
                          ),
                          TextField(
                            onChanged: (value) =>
                                setState(() => _query = sortText(value)),
                            decoration: InputDecoration(
                              prefixIcon: const Icon(AppIcons.search),
                              hintText: l.collectionSearchPlaylists,
                            ),
                          ),
                          const SizedBox(height: 8),
                        ],
                      ],
                    ),
                    if (playlists != null)
                      playlists.when<Widget>(
                        loading: () => const SliverToBoxAdapter(
                          child: LinearProgressIndicator(),
                        ),
                        error: (_, _) => SliverToBoxAdapter(
                          child: TextButton(
                            onPressed: () => ref.invalidate(playlistsProvider),
                            child: Text(l.libraryLoadFailedRetry),
                          ),
                        ),
                        data: (data) {
                          final rows =
                              data?.playlists
                                  .where(
                                    (p) => sortText(p.name).contains(_query),
                                  )
                                  .toList() ??
                              [];
                          if (rows.isEmpty) {
                            return SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.all(16),
                                child: Text(
                                  _query.isEmpty
                                      ? l.playlistEmpty
                                      : l.sortNoLocalMatches,
                                ),
                              ),
                            );
                          }
                          return SliverList.builder(
                            itemCount: rows.length,
                            itemBuilder: (context, index) {
                              final p = rows[index];
                              final exists = p.tracks.any(
                                (t) => t.entry.referenceKeys.contains(
                                  widget.expected.key,
                                ),
                              );
                              final written = _written.contains(p.id);
                              final duplicate = _chosen[p.id] == true;
                              return Row(
                                children: [
                                  Expanded(
                                    child: CheckboxListTile(
                                      contentPadding: EdgeInsets.zero,
                                      secondary: PlaylistCover(
                                        playlist: p,
                                        size: 44,
                                      ),
                                      title: Text(
                                        p.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      subtitle: Text(
                                        duplicate && !written
                                            ? l.collectionAddAnother
                                            : exists || written
                                            ? l.collectionAlreadySaved
                                            : l.playlistTrackCount(
                                                p.tracks.length,
                                              ),
                                      ),
                                      value:
                                          written ||
                                          exists ||
                                          _chosen.containsKey(p.id),
                                      onChanged: _busy || exists || written
                                          ? null
                                          : (checked) => setState(() {
                                              if (checked == true) {
                                                _chosen[p.id] = false;
                                              } else {
                                                _chosen.remove(p.id);
                                              }
                                            }),
                                    ),
                                  ),
                                  if (exists && !written)
                                    IconButton(
                                      tooltip: l.collectionAddAnother,
                                      icon: Icon(
                                        duplicate
                                            ? AppIcons.checkCircle
                                            : AppIcons.copy,
                                      ),
                                      isSelected: duplicate,
                                      onPressed: _busy
                                          ? null
                                          : () => setState(() {
                                              if (duplicate) {
                                                _chosen.remove(p.id);
                                              } else {
                                                _chosen[p.id] = true;
                                              }
                                            }),
                                    ),
                                ],
                              );
                            },
                          );
                        },
                      ),
                  ],
                ),
              ),
              if (_failed)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _libraryWritten || _written.isNotEmpty
                        ? l.collectionPartial
                        : l.collectionWriteFailed,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
              FilledButton(
                onPressed: _busy || count == 0 ? null : () => _save(saveTrack),
                child: _busy
                    ? const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(l.collectionSave(count)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
