import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/library_entry.dart';
import '../domain/local_track_attachment.dart';
import '../domain/local_track_reference.dart';
import 'local_track_provider.dart';
import 'library_dependencies.dart';
import 'playlists_controller.dart';
import '../../playback/application/playback_controller.dart';
import '../../playback/domain/playback_backend.dart';

final localTrackAttachmentsProvider =
    AsyncNotifierProvider<LocalTrackAttachmentController, TrackAttachments>(
      LocalTrackAttachmentController.new,
    );

class LocalTrackAttachmentController extends AsyncNotifier<TrackAttachments> {
  Future<void> _pending = Future.value();

  @override
  Future<TrackAttachments> build() async {
    final store = await ref.watch(localTrackStoreProvider.future);
    return _read(store.root);
  }

  Future<void> attach(LibraryReference anchor, String local) {
    if (anchor.provider == localTrackProvider || localTrackKey(local) == null) {
      throw ArgumentError('An online track and app-owned audio are required');
    }
    return _edit((map) {
      map[anchor.key] = local;
      map[attachmentManualKey(anchor.key)] = local;
    }, requireFile: local);
  }

  Future<void> attachQuality(
    LibraryReference anchor,
    String slot,
    String local, {
    Future<void> Function()? afterWrite,
  }) {
    if (anchor.provider == localTrackProvider ||
        slot.isEmpty ||
        slot.length > 512 ||
        localTrackKey(local) == null) {
      throw ArgumentError(
        'An exact online track, quality and app-owned media are required',
      );
    }
    return _edit(
      (map) {
        final key = attachmentQualityKey(anchor.key, slot);
        final prior = map[key];
        final primary = map[anchor.key];
        // A pre-quality primary is an explicit manual attachment, even when
        // the new download happens to contain the exact same bytes.
        if (primary != null &&
            map[attachmentManualKey(anchor.key)] == null &&
            !attachmentQualityFiles([anchor.key], map).contains(primary)) {
          map[attachmentManualKey(anchor.key)] = primary;
        }
        map[key] = local;
        if (map[attachmentManualKey(anchor.key)] == null &&
            (map[anchor.key] == null || map[anchor.key] == prior)) {
          map[anchor.key] = local;
        }
      },
      requireFile: local,
      afterWrite: afterWrite,
    );
  }

  Future<void> detachQuality(LibraryReference anchor, String slot) =>
      _edit((map) {
        final prior = map.remove(attachmentQualityKey(anchor.key, slot));
        if (prior == null || map[anchor.key] != prior) return;
        final manual = map[attachmentManualKey(anchor.key)];
        if (manual != null) {
          map[anchor.key] = manual;
          return;
        }
        final remaining = attachmentQualityFiles([anchor.key], map);
        if (remaining.isEmpty) {
          map.remove(anchor.key);
        } else {
          map[anchor.key] = remaining.first;
        }
      });

  Future<void> detach(LibraryReference anchor) => _edit((map) {
    map.remove(anchor.key);
    map.remove(attachmentManualKey(anchor.key));
    map.removeWhere(
      (key, _) => key.startsWith(attachmentQualityPrefix(anchor.key)),
    );
  });

  Future<T> _serialize<T>(Future<T> Function() work) {
    final action = _pending.then((_) => work());
    _pending = action.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return action;
  }

  Future<void> _edit(
    void Function(TrackAttachments) apply, {
    String? requireFile,
    Future<void> Function()? afterWrite,
  }) => _serialize(() async {
    final store = await ref.read(localTrackStoreProvider.future);
    if (requireFile != null && await store.mediaFor(requireFile) == null) {
      throw StateError('Local attachment is unavailable');
    }
    final map = Map<String, String>.of(await _read(store.root));
    apply(map);
    await _write(store.root, map);
    // Keep initial collection publication ordered with all attachment
    // mutations, so a deletion cannot erase a binding halfway through save.
    await afterWrite?.call();
  });

  Future<void> _write(Directory root, TrackAttachments map) async {
    await root.create(recursive: true);
    final stage = await root.createTemp('.attachment-');
    try {
      final file = File('${stage.path}/attachments.json');
      await file.writeAsString(jsonEncode(map), flush: true);
      await file.rename(_path(root));
    } finally {
      try {
        await stage.delete(recursive: true);
      } on FileSystemException {
        // Atomic rename is the commit point.
      }
    }
    if (ref.mounted) state = AsyncData(Map.unmodifiable(map));
  }

  /// A failed collection publication can retry using its already attached
  /// private file. Do not save a stale/deleted/replaced quality.
  Future<void> withExistingQuality(
    LibraryReference anchor,
    String slot,
    String local,
    Future<void> Function() action,
  ) => _serialize(() async {
    final store = await ref.read(localTrackStoreProvider.future);
    final map = await _read(store.root);
    if (map[attachmentQualityKey(anchor.key, slot)] != local ||
        await store.mediaFor(local) == null) {
      throw const LocalQualityNoLongerAvailable();
    }
    await action();
  });

  /// Saved local-only tracks (including playlist-only tracks) own their
  /// content independently of attachment slots. Fail closed on read errors.
  Future<Set<String>> standaloneReferences() async {
    final library = ref.read(libraryRepositoryProvider);
    final playlists = ref.read(playlistRepositoryProvider);
    if (library == null || playlists == null) {
      throw StateError('Collection unavailable');
    }
    final saved = await library.read();
    final lists = await playlists.read();
    return {
      for (final entry in saved.savedEntries)
        if (entry.reference.provider == localTrackProvider) entry.reference.url,
      for (final playlist in lists.playlists)
        for (final track in playlist.tracks)
          if (track.entry.reference.provider == localTrackProvider)
            track.entry.reference.url,
    };
  }

  bool offlinePlaybackBusy() {
    final view = ref.read(playbackControllerProvider);
    return view.loading ||
        view.switchingSource ||
        view.switchingQuality ||
        view.recovering;
  }

  bool canDeleteOffline(String reference) {
    final view = ref.read(playbackControllerProvider);
    if (offlinePlaybackBusy() ||
        ref.read(playbackControllerProvider.notifier).localAssetInUse(reference)) {
      return false;
    }
    if (view.phase == PlaybackPhase.active ||
        view.phase == PlaybackPhase.completed) {
      if (view.request?.source.provider == localTrackProvider &&
          (view.request?.source.url == reference ||
              view.qualities.any((q) => q.localReference == reference))) {
        return false;
      }
      if (view.quality?.localReference == reference) return false;
    }
    return true;
  }

  /// Remove exactly the confirmed version, then reclaim its bytes only if
  /// it has no other attachment or independent saved/playlist owner.
  Future<int> deleteVersion(OfflineAttachmentVersion version) =>
      _serialize(() async {
        final store = await ref.read(localTrackStoreProvider.future);
        return store.serializeAssetMutation(() async {
          final map = Map<String, String>.of(await _read(store.root));
          final matching = offlineAttachmentVersions(map)
              .where(
                (v) => v.key == version.key && v.reference == version.reference,
              )
              .firstOrNull;
          if (matching == null || !canDeleteOffline(version.reference)) {
            throw StateError('Offline version changed or is in use');
          }
          final standalone = await standaloneReferences();
          if (!canDeleteOffline(version.reference)) {
            throw StateError('Offline version is in use');
          }
          final anchor = version.anchorKey;
          if (version.slot == null) {
            map.remove(attachmentManualKey(anchor));
            map.remove(anchor);
          } else {
            map.remove(version.key);
            if (map[anchor] == version.reference) map.remove(anchor);
          }
          final manual = map[attachmentManualKey(anchor)];
          final remaining = attachmentQualityFiles([anchor], map);
          if (manual != null) {
            map[anchor] = manual;
          } else if (!map.containsKey(anchor) && remaining.isNotEmpty) {
            map[anchor] = remaining.first;
          }
          await _write(store.root, map);
          if (map.containsValue(version.reference) ||
              standalone.contains(version.reference)) {
            return 0;
          }
          return store.deleteUnusedAsset(
            version.reference,
            canDelete: () => canDeleteOffline(version.reference),
          );
        });
      });

  /// Explicit cleanup of previously detached files; never collects a file
  /// simply because it is absent from the current visible library projection.
  Future<int> deleteOrphan(String reference) => _serialize(() async {
    final store = await ref.read(localTrackStoreProvider.future);
    return store.serializeAssetMutation(() async {
      final map = await _read(store.root);
      final standalone = await standaloneReferences();
      if (map.containsValue(reference) ||
          standalone.contains(reference) ||
          !canDeleteOffline(reference)) {
        throw StateError('Offline file is in use');
      }
      return store.deleteUnusedAsset(
        reference,
        canDelete: () => canDeleteOffline(reference),
      );
    });
  });

  static String _path(Directory root) => '${root.path}/attachments.json';

  static Future<TrackAttachments> _read(Directory root) async {
    try {
      final file = File(_path(root));
      if (await file.length() > 4 * 1024 * 1024) {
        throw const FormatException('Invalid attachment store');
      }
      final data = jsonDecode(await file.readAsString());
      if (data is! Map ||
          data.entries.any(
            (e) =>
                e.key is! String ||
                e.value is! String ||
                localTrackKey(e.value as String) == null,
          )) {
        throw const FormatException('Invalid attachment store');
      }
      return Map.unmodifiable(Map<String, String>.from(data));
    } on PathNotFoundException {
      return const {};
    }
  }
}

class LocalQualityNoLongerAvailable implements Exception {
  const LocalQualityNoLongerAvailable();
}
