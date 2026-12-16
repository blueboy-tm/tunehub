import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:tunehub_core/tunehub_core.dart';

import '../../library/domain/library_entry.dart';
import '../../playback/domain/playback_backend.dart';
import '../domain/offline_media.dart';

/// Private local media storage. A directory enters the catalog only after
/// both the media and its manifest have been written and flushed.
class OfflineMediaStore {
  OfflineMediaStore(
    this.directory, {
    this.maximumBytes = 2 * 1024 * 1024 * 1024,
  });

  final Directory directory;
  final int maximumBytes;
  Completer<void>? _cancel;

  bool get downloading => _cancel != null;

  void cancel() {
    final pending = _cancel;
    if (pending != null && !pending.isCompleted) pending.complete();
  }

  Future<OfflineAsset> download(
    OfflineSelection selection,
    OfflineAuthority authority, {
    void Function(int received, int total)? progress,
    bool Function()? permitted,
  }) async {
    if (downloading) throw StateError('Download in progress');
    if (selection.reference.kind != MusicKind.track ||
        selection.reference.provider == 'Spotify' ||
        selection.variant.isEmpty ||
        selection.variant.length > 128 ||
        !RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(selection.variant) ||
        selection.title.trim().isEmpty ||
        selection.title.length > 512) {
      throw ArgumentError('Invalid offline selection');
    }
    final cancellation = _cancel = Completer<void>();
    Directory? staging;
    StreamIterator<List<int>>? stream;
    RandomAccessFile? output;
    void check() {
      if (cancellation.isCompleted || permitted?.call() == false) {
        throw const OfflineCancelled();
      }
    }

    try {
      final grant = await Future.any([
        authority.authorize(selection),
        cancellation.future.then<AuthorizedMedia>(
          (_) => throw const OfflineCancelled(),
        ),
      ]).timeout(const Duration(seconds: 30));
      check();
      final existing = await list();
      final used = existing.fold(0, (sum, asset) => sum + asset.bytes);
      if (grant.length <= 0 ||
          grant.length > maximumBytes - used ||
          !grant.stillAuthorized()) {
        throw StateError(
          'Offline media exceeds its authorization or storage quota',
        );
      }
      final duplicate = existing
          .where(
            (asset) =>
                asset.selection.reference.key == selection.reference.key &&
                asset.selection.variant == selection.variant &&
                asset.selection.mode == selection.mode,
          )
          .firstOrNull;
      if (duplicate != null) return duplicate;

      await directory.create(recursive: true);
      staging = await directory.createTemp('.partial-');
      final id =
          'media-${staging.uri.pathSegments.where((s) => s.isNotEmpty).last.substring(9)}';
      output = await File('${staging.path}/media').open(mode: FileMode.write);
      stream = StreamIterator(grant.bytes);
      var received = 0;
      final iterator = stream;
      unawaited(cancellation.future.then((_) => iterator.cancel()));
      while (await iterator.moveNext().timeout(const Duration(seconds: 30))) {
        check();
        final chunk = stream.current;
        received += chunk.length;
        if (received > grant.length || !grant.stillAuthorized()) {
          throw StateError('Offline media exceeded its authorization');
        }
        await output.writeFrom(chunk);
        progress?.call(received, grant.length);
      }
      check();
      if (received != grant.length || !grant.stillAuthorized()) {
        throw StateError(
          'Offline media was incomplete or authorization expired',
        );
      }
      await output.flush();
      await output.close();
      output = null;
      await File('${staging.path}/manifest.json').writeAsString(
        jsonEncode({
          'version': 1,
          'reference': selection.reference.toJson(),
          'title': selection.title,
          'variant': selection.variant,
          'mode': selection.mode.name,
          'bytes': received,
          'container': grant.container.name,
        }),
        flush: true,
      );
      check();
      if (!grant.stillAuthorized()) {
        throw StateError('Offline authorization expired');
      }
      await staging.rename('${directory.path}/$id');
      staging = null;
      return OfflineAsset(id, selection, received, grant.container);
    } finally {
      try {
        await stream?.cancel();
        await output?.close();
        if (staging != null) await staging.delete(recursive: true);
      } finally {
        _cancel = null;
      }
    }
  }

  static bool _validId(String id) =>
      RegExp(r'^media-[A-Za-z0-9]+$').hasMatch(id);

  Future<List<OfflineAsset>> list() async {
    if (!await directory.exists()) return const [];
    final assets = <OfflineAsset>[];
    await for (final entry in directory.list(followLinks: false)) {
      final id = entry.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (entry is! Directory || !_validId(id)) continue;
      try {
        final manifest = File('${entry.path}/manifest.json');
        if (await manifest.length() > 8192) continue;
        final data = jsonDecode(await manifest.readAsString()) as Map;
        final reference = LibraryReference.fromJson(
          Json.from(data['reference'] as Map),
        );
        final media = File('${entry.path}/media');
        final length = await media.length();
        if (data['version'] != 1 ||
            data['bytes'] != length ||
            length <= 0 ||
            reference.kind != MusicKind.track ||
            reference.provider == 'Spotify' ||
            data['title'] is! String ||
            data['variant'] is! String ||
            await FileSystemEntity.type(media.path, followLinks: false) !=
                FileSystemEntityType.file) {
          continue;
        }
        final mode = PlaybackMode.values.byName(data['mode'] as String);
        final container = OfflineContainer.values.byName(
          data['container'] as String,
        );
        assets.add(
          OfflineAsset(
            id,
            (
              reference: reference,
              title: data['title'] as String,
              variant: data['variant'] as String,
              mode: mode,
            ),
            length,
            container,
          ),
        );
      } on FormatException {
        continue;
      } on TypeError {
        continue;
      } on ArgumentError {
        continue;
      } on FileSystemException {
        continue;
      }
    }
    assets.sort((a, b) => a.id.compareTo(b.id));
    return List.unmodifiable(assets);
  }

  Future<File> mediaFor(String id) async {
    if (!(await list()).any((asset) => asset.id == id)) {
      throw StateError('Offline media unavailable');
    }
    return File('${directory.path}/$id/media');
  }

  Future<void> remove(String id) async {
    if (!_validId(id)) throw ArgumentError('Invalid offline media ID');
    final path = '${directory.path}/$id';
    if (await FileSystemEntity.type(path, followLinks: false) ==
        FileSystemEntityType.directory) {
      await Directory(path).delete(recursive: true);
    }
  }
}

class OfflineCancelled implements Exception {
  const OfflineCancelled();
}
