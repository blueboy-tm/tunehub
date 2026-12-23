import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/provider_policy/provider_selection.dart';
import '../../features/artwork/application/artwork_access.dart';
import '../../features/discovery/application/detail_entry.dart';
import '../../features/discovery/application/item_actions_controller.dart';
import '../../features/discovery/domain/public_provider_page.dart';
import '../../features/library/application/local_track_attachments.dart';
import '../../features/library/domain/local_track_attachment.dart';
import '../../features/library/domain/library_entry.dart';
import '../../features/library/presentation/manage_local_attachment.dart';
import '../../features/library/presentation/offline_storage_manager.dart';
import '../../features/library/application/library_dependencies.dart';
import '../../features/library/application/library_editor.dart';
import '../../features/library/application/playlists_controller.dart';
import '../../features/library/application/saved_items_controller.dart';
import '../../features/library/data/custom_cover_import.dart';
import '../../features/library/domain/library_repository.dart';
import '../../features/library/presentation/add_to_collection.dart';
import '../../features/library/presentation/personal_artwork.dart';
import '../../features/library/presentation/saved_item_action.dart';
import '../../features/playback/application/music_queue.dart';
import '../../features/playback/application/playback_controller.dart';
import '../../features/playback/application/playback_discovery.dart';
import '../../features/playback/application/playback_selection.dart';
import '../../features/settings/application/provider_policy_controller.dart';
import '../../l10n/generated/app_localizations.dart';
import '../navigation/navigation.dart';
import '../theme/app_icons.dart';
import 'context_actions.dart';

enum ItemActionOrigin { browse, detail, library, playlist, nowPlaying, queue }

class ItemActions extends ConsumerWidget {
  const ItemActions({
    super.key,
    required this.item,
    this.entry,
    this.menuKey,
    this.onPlay,
    this.onShuffleAlbum,
    this.origin = ItemActionOrigin.browse,
    this.remove,
    this.preferredProvider,
    this.explicitCandidate = false,
  });

  final MusicItem item;
  final DetailEntry? entry;
  final GlobalKey<ContextActionsButtonState>? menuKey;
  final VoidCallback? onPlay;
  final VoidCallback? onShuffleAlbum;
  final ItemActionOrigin origin;
  final ItemMenuAction? remove;
  final String? preferredProvider;
  final bool explicitCandidate;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context)!;
    final selection = ref.watch(providerPolicyControllerProvider);
    final track = item.kind == MusicKind.track;
    final detail = origin == ItemActionOrigin.detail;
    final player = origin == ItemActionOrigin.nowPlaying;
    final queue = origin == ItemActionOrigin.queue;
    final possible =
        explicitCandidate ||
        item.source['candidate'] == true ||
        (item.matchStatus?.startsWith('possible') ?? false);
    final anchors = possible ? const <LibraryReference>[] : attachmentAnchors(item);
    final attachments = anchors.isEmpty ? const <String, String>{}
        : ref.watch(localTrackAttachmentsProvider).asData?.value ?? const <String, String>{};
    final existingAttachment = anchors.where((link) => attachments.containsKey(link.key)).firstOrNull;
    final target = existingAttachment ??
        anchors.where((link) => link.provider == preferredProvider).firstOrNull ??
        anchors.firstOrNull;
    final playableItem = withAttachedAudio(item, attachments);
    final direct = selectPlaybackSource(playableItem, selection) != null;
    final playable =
        track &&
        (direct ||
            (canDiscoverPlayback(item, selection) &&
                ref.watch(playbackDiscoveryEntryProvider) != null));
    final sourcePicker = playable && !possible
        ? ref.watch(sourcePickerOpenerProvider)
        : null;
    final saved = !track && !detail && remove == null
        ? watchSavedItemAction(ref, item)
        : null;
    final hasDestination =
        track &&
        !detail &&
        !player &&
        (ref.watch(libraryRepositoryProvider) != null ||
            ref.watch(playlistRepositoryProvider) != null) &&
        savedItemReference(
              item,
              selection,
              preferredProvider: preferredProvider,
            ) !=
            null;
    final pages = [
      for (final provider in selection.priority)
        if (selection.enabled.contains(provider) &&
            publicProviderPage(provider, item.links[provider]) != null)
          ItemMenuAction(
            l.originalProviderPage(providerNames[provider] ?? provider),
            AppIcons.arrowSquareOut,
            () => _openPage(context, ref, provider),
          ),
    ];

    // Artist search can group exact provider profiles as possible_profiles
    // without proving equivalence. Once the user opens an artist detail, its
    // selected exact provider page can be refreshed using that same entry;
    // this is not a request to accept or combine possible identities.
    final artistDetailCanRefresh = detail &&
        item.kind == MusicKind.artist &&
        entry != null &&
        !explicitCandidate &&
        item.source['candidate'] != true &&
        item.matchStatus == 'possible_profiles' &&
        entry!.seed.links.entries.any((link) =>
            selection.enabled.contains(link.key) &&
            item.links[link.key] == link.value &&
            publicProviderPage(link.key, link.value) != null);
    final related = [
      if (entry != null && !possible && item.kind != MusicKind.artist)
        for (final kind in [MusicKind.artist, if (track) MusicKind.album])
          for (final row
              in entry!
                  .rows(kind)
                  .where(
                    (row) =>
                        row.links.keys.any(selection.enabled.contains) &&
                        row.source['candidate'] != true &&
                        !(row.matchStatus?.startsWith('possible') ?? false),
                  )
                  .take(2))
            ItemMenuAction(
              kind == MusicKind.artist
                  ? l.viewKnownArtist(row.name)
                  : l.viewKnownAlbum(row.name),
              kind == MusicKind.artist ? AppIcons.user : AppIcons.disc,
              () {
                if (row.links.keys.any(
                  ref.read(providerPolicyControllerProvider).enabled.contains,
                )) {
                  showDetail(context, row);
                }
              },
            ),
    ];
    final more = <ItemMenuAction>[
      if (playable && !possible && !queue)
        ItemMenuAction(l.recommendationsStartRadio, AppIcons.musicNote,
          () => ref.read(playbackControllerProvider.notifier).startTrackRadio(playableItem)),
      if (target != null && !queue)
        ItemMenuAction(
          existingAttachment == null ? l.attachLocalAudio : l.replaceLocalAudio,
          AppIcons.localAudio,
          () => chooseLocalAttachment(context, ref, target, item,
              replacing: existingAttachment != null),
        ),
      if (existingAttachment != null && !queue)
        ItemMenuAction(l.offlineStorageTitle, AppIcons.database,
          () => openOfflineStorageManager(context, anchors: anchors.map((a) => a.key).toSet())),

      if (sourcePicker != null && !detail && !player)
        ItemMenuAction(
          l.sourceSelection,
          AppIcons.headphones,
          () => sourcePicker(context, playableItem),
        ),
      if (related.isNotEmpty)
        ItemMenuAction.group(
          l.contextRelated,
          AppIcons.forward(context),
          related,
        ),
      ..._artworkActions(context, ref),
      if (pages.length == 1) pages.single,
      if (pages.length > 1)
        ItemMenuAction.group(
          l.contextProviderPages,
          AppIcons.arrowSquareOut,
          pages,
        ),
    ];
    final advanced = <ItemMenuAction>[
      for (final (id, label, icon) in [
        ('refresh', l.refreshDetails, AppIcons.arrowClockwise),
        ('missing', l.resolveMissingSources, AppIcons.search),
        ('scratch', l.searchAgainFromScratch, AppIcons.arrowsClockwise),
      ])
        ItemMenuAction(label, icon, () => _technical(context, ref, id)),
      if (pages.isNotEmpty)
        ItemMenuAction.group(
          l.contextRefreshProviders,
          AppIcons.arrowClockwise,
          [
            for (final p in selection.priority)
              if (selection.enabled.contains(p) &&
                  publicProviderPage(p, item.links[p]) != null)
                ItemMenuAction(
                  l.refreshProvider(providerNames[p] ?? p),
                  AppIcons.arrowClockwise,
                  () => _technical(context, ref, p),
                ),
          ],
        ),
      ItemMenuAction(
        l.clearItemCache,
        AppIcons.database,
        () => _technical(context, ref, 'clear'),
      ),
      ItemMenuAction(
        l.viewDiagnostics,
        AppIcons.info,
        () => _technical(context, ref, 'inspect'),
      ),
    ];

    return ContextActionsButton(
      key: menuKey,
      title: item.name,
      subtitle: item.artists.join(', '),
      artwork: _ItemMenuArtwork(
        item: item,
        preferredProvider: preferredProvider,
      ),
      actions: [
        if (playable && !detail && !player && !queue)
          ItemMenuAction(
            direct ? l.play : l.findPlayableSource,
            AppIcons.play,
            onPlay ??
                () => ref
                    .read(playbackControllerProvider.notifier)
                    .playTrack(playableItem),
          ),
        if (onPlay != null && item.kind == MusicKind.album) ...[
          ItemMenuAction(l.contextPlayAlbum, AppIcons.play, onPlay),
          if (onShuffleAlbum != null)
            ItemMenuAction(
              l.contextShuffleAlbum,
              AppIcons.shuffle,
              onShuffleAlbum,
            ),
        ],
        if (hasDestination)
          ItemMenuAction(
            l.collectionAdd,
            AppIcons.collection,
            () => openAddToCollection(
              context,
              ref,
              item,
              preferredProvider: preferredProvider,
            ),
          ),
        if (playable && !queue && !possible) ...[
          ItemMenuAction(
            l.queuePlayNext,
            AppIcons.playNext,
            () => _addToQueue(context, ref, next: true),
          ),
          ItemMenuAction(
            l.queueAdd,
            AppIcons.queue,
            () => _addToQueue(context, ref, next: false),
          ),
        ],
        if (saved?.enabled == true && saved!.phase != SavedItemPhase.saved)
          ItemMenuAction(
            saved.label(l, item.kind),
            saved.icon(item.kind),
            () => performSavedItemAction(context, ref, item, saved),
          ),
        if (!detail && !possible)
          ItemMenuAction(
            switch (item.kind) {
              MusicKind.track => l.contextTrackDetails,
              MusicKind.album => l.contextAlbumDetails,
              MusicKind.artist => l.contextArtistDetails,
            },
            AppIcons.forward(context),
            () => showDetail(context, withoutAttachedAudio(item)),
          ),
        if (more.isNotEmpty)
          ItemMenuAction.group(l.contextMore, AppIcons.dotsThree, more),
        if ((!possible || artistDetailCanRefresh) &&
            item.links.keys.any(selection.enabled.contains))
          ItemMenuAction.group(l.settingsAdvanced, AppIcons.settings, advanced),
        if (saved?.enabled == true && saved!.phase == SavedItemPhase.saved)
          ItemMenuAction(
            saved.label(l, item.kind),
            saved.icon(item.kind),
            () => performSavedItemAction(context, ref, item, saved),
            destructive: true,
          ),
        ?remove,
      ],
    );
  }

  List<ItemMenuAction> _artworkActions(BuildContext context, WidgetRef ref) {
    if (item.kind == MusicKind.artist ||
        ref.watch(libraryRepositoryProvider) is! LibraryEditingRepository ||
        ref.watch(libraryEditorProvider)) {
      return const [];
    }
    final reference = savedItemReference(
      item,
      ref.watch(providerPolicyControllerProvider),
      preferredProvider: preferredProvider,
    );
    if (reference == null) return const [];
    final snapshot = ref.watch(librarySnapshotProvider).asData?.value;
    final saved = snapshot?.entryFor(reference);
    if (saved == null || saved.referenceUnavailable) return const [];
    final l = AppLocalizations.of(context)!;
    Future<void> edit({required bool restore}) async {
      try {
        final bytes = restore ? null : await pickCustomCover();
        if (!context.mounted || (!restore && bytes == null)) return;
        await ref.read(libraryEditorProvider.notifier).setCover(saved, bytes);
      } catch (_) {
        if (context.mounted) _notice(context, l.libraryWriteFailed);
      }
    }

    return [
      ItemMenuAction(
        l.contextChangeArtwork,
        AppIcons.image,
        () => edit(restore: false),
      ),
      if (snapshot?.coverFor(saved) != null)
        ItemMenuAction(
          l.contextRestoreArtwork,
          AppIcons.arrowCounterClockwise,
          () => edit(restore: true),
        ),
    ];
  }

  void _addToQueue(BuildContext context, WidgetRef ref, {required bool next}) {
    final policy = ref.read(providerPolicyControllerProvider);
    final attachments = ref.read(localTrackAttachmentsProvider).asData?.value;
    final queued = attachments == null ? item : withAttachedAudio(item, attachments);
    if (selectPlaybackSource(queued, policy) == null &&
        (!canDiscoverPlayback(queued, policy) ||
            ref.read(playbackDiscoveryEntryProvider) == null)) {
      return;
    }
    ref.read(musicQueueProvider.notifier).add(queued, next: next);
    _notice(context, AppLocalizations.of(context)!.queueAdded);
  }

  Future<void> _openPage(
    BuildContext context,
    WidgetRef ref,
    String provider,
  ) async {
    final policy = ref.read(providerPolicyControllerProvider);
    final uri = policy.enabled.contains(provider)
        ? publicProviderPage(provider, item.links[provider])
        : null;
    try {
      if (uri != null &&
          await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        return;
      }
    } catch (_) {
      // Platform errors can contain the original URL.
    }
    if (context.mounted) {
      _notice(context, AppLocalizations.of(context)!.couldNotOpenThisLink);
    }
  }

  Future<void> _technical(
    BuildContext context,
    WidgetRef ref,
    String action,
  ) async {
    final enabled = ref.read(providerPolicyControllerProvider).enabled;
    if (!item.links.keys.any(enabled.contains) ||
        (providerNames.containsKey(action) && !enabled.contains(action))) {
      return;
    }
    final controller = ref.read(itemActionsControllerProvider);
    final target = entry ?? controller.entryFor(item);
    final l = AppLocalizations.of(context)!;
    if (action == 'clear') {
      try {
        await controller.clear(target);
        if (context.mounted) _notice(context, l.itemCacheCleared);
      } catch (_) {
        if (context.mounted) _notice(context, l.itemCacheClearFailed);
      }
    } else if (action == 'inspect') {
      final report = controller.report(target);
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            appBar: AppBar(title: Text(l.viewDiagnostics)),
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: SelectableText(report),
            ),
          ),
        ),
      );
    } else {
      final work = controller.refresh(target, action);
      if (entry == null) openDetailEntry(context, target);
      await work;
    }
  }

  void _notice(BuildContext context, String message) =>
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text(message)));
}

class _ItemMenuArtwork extends ConsumerWidget {
  const _ItemMenuArtwork({required this.item, this.preferredProvider});
  final MusicItem item;
  final String? preferredProvider;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final artwork = PersonalArtwork(
      access: ref.watch(artworkAccessProvider),
      item: item,
      size: 48,
      preferredProvider: preferredProvider,
    );
    return item.kind == MusicKind.artist ? ClipOval(child: artwork) : artwork;
  }
}
