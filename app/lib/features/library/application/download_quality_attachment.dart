import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/dependencies.dart';
import '../data/direct_media_download.dart';
import '../data/local_track_store.dart';
import '../domain/library_entry.dart';
import '../domain/local_track_attachment.dart';
import '../domain/local_track_reference.dart';
import 'local_track_attachments.dart';
import 'library_dependencies.dart';
import 'playlists_controller.dart';
import '../domain/library_repository.dart';
import '../domain/playlist_repository.dart';
import 'local_track_provider.dart';
import 'package:tunehub_core/tunehub_core.dart';

/// Transfers may run in parallel, but destination selection and durable
/// attachment publication share one ordered commit lane across downloads.
class DownloadCommitLane {
  Future<void> _tail = Future.value();
  Future<void> run(Future<void> Function() action) {
    final next = _tail.then((_) => action());
    _tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }
}

final _downloadCommitLaneProvider = Provider<DownloadCommitLane>(
  (_) => DownloadCommitLane(),
);

final qualityDownloadProvider = Provider<QualityDownload Function()>(
  (ref) =>
      () => QualityDownload(
        () => ref.read(localTrackStoreProvider.future),
        (anchor, slot, reference) => ref
            .read(localTrackAttachmentsProvider.notifier)
            .attachQuality(anchor, slot, reference),
        (item, requested) async => collectionDownloadDestination(
          item,
          requested,
          ref.read(libraryRepositoryProvider),
          ref.read(playlistRepositoryProvider),
          attachments: await ref.read(localTrackAttachmentsProvider.future),
        ),
        (item) {
          if (item.source['artwork'] is Map) {
            final discovery = ref.read(discoveryProvider);
            for (final anchor in attachmentAnchors(item)) {
              discovery.rememberPresentedTrackArtwork(
                item,
                anchor.provider,
                anchor.url,
              );
            }
          }
        },
        finalize: ref.read(_downloadCommitLaneProvider).run,
        attachAndPublish: (anchor, slot, local, publish) => ref
            .read(localTrackAttachmentsProvider.notifier)
            .attachQuality(anchor, slot, local, afterWrite: publish),
        retryExisting: (anchor, slot, local, action) => ref
            .read(localTrackAttachmentsProvider.notifier)
            .withExistingQuality(anchor, slot, local, action),
      ),
);

class QualityDownload {
  QualityDownload(
    this._store,
    this._attach,
    this._destination,
    this._rememberArtwork, {
    Future<void> Function(Future<void> Function())? finalize,
    this.retryExisting,
    this.attachAndPublish,
  }) : _finalize = finalize ?? ((action) => action());
  final Future<LocalTrackStore> Function() _store;
  final Future<void> Function(LibraryReference, String, String) _attach;
  final Future<DownloadDestination> Function(MusicItem, LibraryReference)
  _destination;
  final void Function(MusicItem) _rememberArtwork;
  final Future<void> Function(Future<void> Function()) _finalize;
  final Future<void> Function(
    LibraryReference,
    String,
    String,
    Future<void> Function(),
  )?
  retryExisting;
  final Future<void> Function(
    LibraryReference,
    String,
    String,
    Future<void> Function(),
  )?
  attachAndPublish;
  final _download = DirectMediaDownload();
  bool _cancelled = false;
  bool _committing = false;

  void cancel() {
    if (_committing) return;
    _cancelled = true;
    _download.cancel();
  }

  Future<void> run({
    required Uri url,
    required MusicItem item,
    required LibraryReference anchor,
    required AttachmentQualitySlot slot,
    required void Function(int, int?) onProgress,
    void Function(int, int)? onChunks,
    required void Function() onFinishing,
  }) async {
    final store = await _store();
    if (_cancelled) throw const DownloadCancelled();
    LocalTrackDraft? draft;
    try {
      draft = await _download.prepare(
        store,
        url,
        video: slot.mode == 'video',
        bitrate: slot.bitrate,
        height: slot.height,
        onProgress: onProgress,
        onChunks: onChunks,
      );
      if (_cancelled) throw const DownloadCancelled();
      _committing = true;
      onFinishing();
      final prepared = draft;
      await _finalize(() async {
        final destination = await _destination(item, anchor);
        await store.commit(prepared);
        _rememberArtwork(item);
        final reference = prepared.item.links[localTrackProvider]!;
        Future<void> retrySave() async {
          final recover = retryExisting;
          if (recover == null) throw const LocalQualityNoLongerAvailable();
          try {
            await _finalize(
              () => recover(
                destination.anchor,
                slot.id,
                reference,
                destination.ensureSaved,
              ),
            );
          } on LocalQualityNoLongerAvailable {
            rethrow;
          } catch (_) {
            throw DownloadLibrarySaveFailed(retrySave);
          }
        }

        Future<void> publish() async {
          try {
            await destination.ensureSaved();
          } catch (_) {
            throw DownloadLibrarySaveFailed(
              retryExisting == null ? null : retrySave,
            );
          } finally {
            // Publication owns the attachment mutation lane. Release this
            // transfer's reservation before a queued deletion can enter it.
            // The outer finally still covers failures before publication.
            await prepared.dispose();
          }
        }

        final combined = attachAndPublish;
        if (combined != null) {
          await combined(destination.anchor, slot.id, reference, publish);
        } else {
          await _attach(destination.anchor, slot.id, reference);
          await publish();
        }
      });
    } finally {
      await draft?.dispose();
    }
  }
}

class DownloadLibrarySaveFailed implements Exception {
  const DownloadLibrarySaveFailed([this.retrySave]);
  final Future<void> Function()? retrySave;
}

class DownloadDestination {
  const DownloadDestination(this.anchor, this.ensureSaved);
  final LibraryReference anchor;
  final Future<void> Function() ensureSaved;
}

/// Re-check both collections after a completed transfer. Only exact trusted
/// anchors count, not titles or shared local assets. Do not duplicate a track
/// already present solely in a playlist. Save the selected online identity,
/// never a standalone file identity.
Future<DownloadDestination> collectionDownloadDestination(
  MusicItem item,
  LibraryReference requested,
  LibraryRepository? library,
  PlaylistRepository? playlists, {
  TrackAttachments attachments = const {},
}) async {
  if (library == null) throw StateError('Personal library unavailable');
  final anchors = attachmentAnchors(item);
  if (!anchors.any((a) => a.key == requested.key)) {
    throw StateError('Download identity is unavailable');
  }
  Future<Set<String>> knownKeys() async {
    final saved = await library.read();
    final lists = await playlists?.read();
    final entries = <LibraryEntry>[
      ...saved.entries,
      for (final playlist in lists?.playlists ?? [])
        for (final slot in playlist.tracks) slot.entry,
    ];
    final relevant = anchors.map((a) => a.key).toSet();
    if (entries.any(
      (e) =>
          e.referenceUnavailable &&
          e.referenceKeys.intersection(relevant).isNotEmpty,
    )) {
      throw StateError('Download identity is unavailable');
    }
    return {
      for (final entry in entries.where((e) => !e.referenceUnavailable))
        ...entry.referenceKeys,
    };
  }

  final keys = await knownKeys();
  final existing = keys.contains(requested.key)
      ? requested
      : anchors.where((a) => keys.contains(a.key)).firstOrNull;
  final attached = anchors
      .where((a) => attachments.containsKey(a.key))
      .toList();
  if (attached.map((a) => attachments[a.key]).toSet().length > 1) {
    throw StateError('Conflicting local attachment identities');
  }
  final target =
      attached.where((a) => a.key == existing?.key).firstOrNull ??
      attached.firstOrNull ??
      existing ??
      requested;
  if (existing != null) {
    // Never create a second incompatible primary or hide the download from
    // a collection which has not persisted the matching identity.
    if (!keys.contains(target.key)) {
      throw StateError('Attachment anchor is not known to the collection');
    }
  }
  return DownloadDestination(target, () async {
    // Recheck the actual owner after publishing the file, even if the track
    // was already saved before finalization. A removed playlist is not success.
    final latest = await knownKeys();
    if (latest.contains(target.key)) return;
    final entry = await library.save(
      MusicItem(
        kind: item.kind,
        name: item.name,
        artists: item.artists,
        links: {target.provider: target.url},
      ),
      target.provider,
      enabled: {target.provider},
    );
    if (entry.referenceUnavailable ||
        !(await knownKeys()).contains(target.key)) {
      throw StateError('Download identity is unavailable');
    }
  });
}
