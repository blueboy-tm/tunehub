import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/provider_policy/provider_selection.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../shared/theme/app_icons.dart';
import '../../playback/application/playback_controller.dart';
import '../../playback/domain/playback_backend.dart';
import '../../playback/presentation/playback_controls.dart';
import '../application/local_track_attachments.dart';
import '../application/local_track_provider.dart';
import '../application/playlists_controller.dart';
import '../application/saved_items_controller.dart';
import '../domain/local_track_attachment.dart';

Future<void> openOfflineStorageManager(
  BuildContext context, {
  Set<String>? anchors,
}) {
  final container = ProviderScope.containerOf(context, listen: false);
  return showDialog<void>(
    context: context,
    builder: (_) => UncontrolledProviderScope(
      container: container,
      child: _OfflineStorageManager(anchors: anchors),
    ),
  );
}

class _OfflineStorageManager extends ConsumerStatefulWidget {
  const _OfflineStorageManager({this.anchors});
  final Set<String>? anchors;
  @override
  ConsumerState<_OfflineStorageManager> createState() =>
      _OfflineStorageManagerState();
}

class _OfflineStorageManagerState
    extends ConsumerState<_OfflineStorageManager> {
  late Future<(Map<String, int>, Set<String>, Map<String, String>)> _inventory;
  bool _busy = false;
  final _reclaimed = <String>{};
  String? _notice;

  @override
  void initState() {
    super.initState();
    _inventory = _load();
  }

  Future<(Map<String, int>, Set<String>, Map<String, String>)> _load() async {
    final controller = ref.read(localTrackAttachmentsProvider.notifier);
    final store = await ref.read(localTrackStoreProvider.future);
    final sizes = await store.assetSizes();
    final standalone = await controller.standaloneReferences();
    final titles = <String, String>{};
    for (final file in sizes.keys) {
      final tags = await store.tagsFor(file);
      if (tags?['title'] case final String title) titles[file] = title;
    }
    return (sizes, standalone, titles);
  }

  String _size(BuildContext context, int bytes) {
    final l = AppLocalizations.of(context)!;
    return l.offlineStorageSize((bytes / (1024 * 1024)).toStringAsFixed(2));
  }

  String _label(BuildContext context, OfflineAttachmentVersion version) {
    final l = AppLocalizations.of(context)!;
    final slot = version.slot;
    if (slot == null) return l.attachLocalAudio;
    return '${providerNames[slot.provider] ?? slot.provider} · ${playbackQualityLabel(context, PlaybackQuality(mode: slot.mode == 'video' ? PlaybackMode.video : PlaybackMode.audio, codec: slot.codec, bitrate: slot.bitrate, height: slot.height, hls: slot.isHls, renditionId: slot.renditionId, distinguishRendition: slot.renditionId != null))}';
  }

  Future<void> _remove({
    OfflineAttachmentVersion? version,
    required String reference,
  }) async {
    if (_busy) return;
    final l = AppLocalizations.of(context)!;
    final controller = ref.read(localTrackAttachmentsProvider.notifier);
    if (controller.offlinePlaybackBusy()) {
      setState(() => _notice = l.offlineStoragePlaybackBusy);
      return;
    }
    final stopRequired = !controller.canDeleteOffline(reference);
    final requestBefore = ref.read(playbackControllerProvider).request;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(l.offlineStorageDelete),
        content: Text(
          stopRequired ? l.offlineStorageStopConfirm : l.offlineStorageConfirm,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(l.playlistCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(
              stopRequired
                  ? l.offlineStorageStopDelete
                  : l.offlineStorageDelete,
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      if (!controller.canDeleteOffline(reference)) {
        if (!stopRequired ||
            controller.offlinePlaybackBusy() ||
            !identical(
              ref.read(playbackControllerProvider).request,
              requestBefore,
            )) {
          _notice = l.offlineStoragePlaybackBusy;
          return;
        }
        await ref
            .read(playbackControllerProvider.notifier)
            .stop(clearQueue: false);
        if (!mounted) return;
      }
      final bytes = version == null
          ? await controller.deleteOrphan(reference)
          : await controller.deleteVersion(version);
      if (!mounted) return;
      if (bytes > 0) _reclaimed.add(reference);
      _notice = bytes == 0
          ? l.offlineStorageRetained
          : l.offlineStorageFreed(_size(context, bytes));
    } catch (_) {
      if (!mounted) return;
      _notice = l.offlineStorageFailed;
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _inventory = _load();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final attachments = ref.watch(localTrackAttachmentsProvider);
    // Rebuild on source/quality changes, without position ticks.
    ref.watch(
      playbackControllerProvider.select(
        (v) => (
          v.phase,
          v.request,
          v.quality,
          v.pendingSource,
          v.switchingQuality,
          v.recovering,
        ),
      ),
    );
    final saved = ref.watch(librarySnapshotProvider).asData?.value;
    final lists = ref.watch(playlistsProvider).asData?.value;
    final names = <String, String>{
      for (final entry in saved?.entries ?? [])
        for (final key in entry.referenceKeys) key: entry.name,
      for (final playlist in lists?.playlists ?? [])
        for (final track in playlist.tracks)
          for (final key in track.entry.referenceKeys) key: track.entry.name,
    };
    return AlertDialog(
      title: Text(l.offlineStorageTitle),
      content: SizedBox(
        width: 440,
        child: FutureBuilder(
          future: _inventory,
          builder: (context, snapshot) {
            final map = attachments.asData?.value;
            final data = snapshot.data;
            if (snapshot.hasError || attachments.hasError) {
              return Text(l.offlineStorageFailed);
            }
            if (map == null || data == null) {
              return const Center(child: CircularProgressIndicator());
            }
            final (stored, standalone, titles) = data;
            // FutureBuilder retains its previous inventory during refresh.
            // A confirmed physical deletion must immediately disappear.
            final sizes = {
              for (final entry in stored.entries)
                if (!_reclaimed.contains(entry.key) ||
                    map.containsValue(entry.key))
                  entry.key: entry.value,
            };
            final versions = offlineAttachmentVersions(map)
                .where(
                  (v) =>
                      widget.anchors == null ||
                      widget.anchors!.contains(v.anchorKey),
                )
                .toList();
            final orphans = widget.anchors == null
                ? sizes.keys
                      .where(
                        (f) => !map.containsValue(f) && !standalone.contains(f),
                      )
                      .toList()
                : <String>[];
            final protected = widget.anchors == null
                ? sizes.keys
                      .where(
                        (f) => standalone.contains(f) && !map.containsValue(f),
                      )
                      .toList()
                : <String>[];
            final total = widget.anchors == null
                ? sizes.values.fold(0, (a, b) => a + b)
                : versions
                      .map((v) => v.reference)
                      .toSet()
                      .fold(0, (sum, f) => sum + (sizes[f] ?? 0));
            return SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(l.offlineStorageUsed(_size(context, total))),
                  Text(l.offlineStorageExplanation),
                  if (_busy) const LinearProgressIndicator(),
                  if (_notice != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        _notice!,
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    ),
                  if (versions.isEmpty && orphans.isEmpty && protected.isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(l.offlineStorageEmpty),
                    ),
                  for (final v in versions)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        names[v.anchorKey] ??
                            titles[v.reference] ??
                            _label(context, v),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${_label(context, v)} · ${_size(context, sizes[v.reference] ?? 0)}',
                      ),
                      trailing: IconButton(
                        key: ValueKey(('delete-offline-version', v.key)),
                        tooltip: l.offlineStorageDelete,
                        onPressed: _busy
                            ? null
                            : () => _remove(version: v, reference: v.reference),
                        icon: const Icon(AppIcons.trash),
                      ),
                    ),
                  if (protected.isNotEmpty) ...[
                    const Divider(),
                    Text(
                      l.offlineStorageLocalOnly,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    Text(l.offlineStorageLocalOnlyHint),
                    for (final reference in protected)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          titles[reference] ?? l.offlineStorageLocalOnly,
                        ),
                        subtitle: Text(_size(context, sizes[reference] ?? 0)),
                        trailing: const Icon(AppIcons.shield),
                      ),
                  ],
                  if (orphans.isNotEmpty) ...[
                    const Divider(),
                    Text(
                      l.offlineStorageUnused,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    for (final reference in orphans)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          titles[reference] ?? l.offlineStorageUnused,
                        ),
                        subtitle: Text(_size(context, sizes[reference] ?? 0)),
                        trailing: IconButton(
                          key: ValueKey(('delete-offline-orphan', reference)),
                          tooltip: l.offlineStorageDelete,
                          onPressed: _busy
                              ? null
                              : () => _remove(reference: reference),
                          icon: const Icon(AppIcons.trash),
                        ),
                      ),
                  ],
                ],
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: Text(MaterialLocalizations.of(context).closeButtonLabel),
        ),
      ],
    );
  }
}
