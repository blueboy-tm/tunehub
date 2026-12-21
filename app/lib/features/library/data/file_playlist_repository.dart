import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:tunehub_core/tunehub_core.dart';

import '../domain/library_entry.dart';
import '../domain/personal_playlist.dart';
import '../domain/playlist_repository.dart';

/// Independent personal document, with no cache eviction or Favorites coupling.
class FilePlaylistRepository implements PlaylistRepository {
  final File file;
  final LibraryIdentity? Function(LibraryReference reference)? identityFor;
  final DateTime Function() _clock;
  final _changes = StreamController<void>.broadcast();
  Future<void> _pending = Future.value();
  // These transformations are ordered with reads and user edits. If storage
  // is unavailable, keep the pending evidence rather than serving stale aliases.
  final _pendingIdentity = <PlaylistSnapshot Function(PlaylistSnapshot)>[];
  bool _identityErrorReported = false;

  FilePlaylistRepository(this.file, {this.identityFor, DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  Future<T> _serialize<T>(Future<T> Function() action) {
    final operation = _pending.then((_) => action());
    _pending = operation.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return operation;
  }

  Future<T> _enqueue<T>(Future<T> Function() action) => _serialize(() async {
    await _flushIdentity();
    return action();
  });

  Future<PlaylistSnapshot> _load() async {
    // Read directly so inaccessible storage isn't mistaken for a missing file.
    try {
      return PlaylistSnapshot.fromJson(Json.from(jsonDecode(await file.readAsString()) as Map));
    } on PathNotFoundException {
      return PlaylistSnapshot();
    } on FormatException {
      throw const FormatException('Invalid or unsupported playlists');
    } on TypeError {
      throw const FormatException('Invalid or unsupported playlists');
    } on ArgumentError {
      throw const FormatException('Invalid or unsupported playlists');
    }
  }

  Future<void> _write(PlaylistSnapshot snapshot) async {
    await file.parent.create(recursive: true);
    final temp = await file.parent.createTemp('.playlist-write-');
    try {
      final staged = File('${temp.path}${Platform.pathSeparator}playlists.json');
      await staged.writeAsString(jsonEncode(snapshot.toJson()), flush: true);
      await staged.rename(file.absolute.path);
    } finally {
      // The rename is the commit point; cleanup must not make a committed
      // identity update look failed or mask an earlier write error.
      try {
        await temp.delete(recursive: true);
      } on FileSystemException {
        // Best effort for this temporary directory.
      }
    }
    _changes.add(null);
  }

  @override
  Future<PlaylistSnapshot> read() => _enqueue(_load);

  @override
  Stream<PlaylistSnapshot> watch() => Stream.multi((controller) {
    var active = true;
    void refresh() {
      unawaited(read().then<void>((snapshot) {
        if (active) controller.add(snapshot);
      }, onError: (Object error, StackTrace stack) {
        if (active) controller.addError(error, stack);
      }));
    }
    final subscription = _changes.stream.listen((_) => refresh());
    controller.onCancel = () async {
      active = false;
      await subscription.cancel();
    };
    refresh();
  });

  @override
  Future<int> create(String name) => _enqueue(() async {
    final before = await _load();
    final playlist = PersonalPlaylist(id: before.nextId, name: name, createdAt: _clock());
    await _write(PlaylistSnapshot(nextId: before.nextId + 1,
        playlists: [...before.playlists, playlist]));
    return playlist.id;
  });

  Future<void> _edit(int id, PersonalPlaylist Function(PersonalPlaylist, int) change,
      {bool allocate = false}) => _enqueue(() async {
    final before = await _load();
    final selected = before.find(id);
    if (selected == null) throw StateError('Playlist unavailable');
    final after = change(selected, before.nextId);
    if (identical(after, selected)) return;
    await _write(PlaylistSnapshot(nextId: before.nextId + (allocate ? 1 : 0),
        playlists: [for (final p in before.playlists) p.id == id ? after : p]));
  });

  @override
  Future<void> rename(int id, String name) => _edit(id, (p, _) => p.copy(name: name));

  @override
  Future<void> delete(int id) => _enqueue(() async {
    final before = await _load();
    if (before.find(id) == null) return;
    await _write(PlaylistSnapshot(nextId: before.nextId,
        playlists: before.playlists.where((p) => p.id != id).toList()));
  });

  @override
  Future<void> addTrack(int id, MusicItem item, LibraryReference reference,
      {required Set<String> enabled, bool allowDuplicate = true}) {
    if (item.kind != MusicKind.track || reference.kind != MusicKind.track ||
        !enabled.contains(reference.provider) ||
        item.links[reference.provider] != reference.url) {
      throw ArgumentError('An explicit enabled track is required');
    }
    final name = item.name;
    final artists = List<String>.of(item.artists);
    return _edit(id, (p, slot) {
      final proof = identityFor?.call(reference);
      var recording = LibrarySnapshot(nextId: slot + 1, entries: [
        LibraryEntry(id: slot, reference: reference, name: name,
            artists: artists, addedAt: _clock()),
      ]);
      if (proof != null && proof.contains(reference)) recording = recording.reconcile(proof);
      final keys = recording.entries.single.referenceKeys;
      if (!allowDuplicate && p.tracks.any((track) =>
          track.entry.referenceKeys.intersection(keys).isNotEmpty)) {
        return p;
      }
      return p.copy(tracks: [...p.tracks, PlaylistTrack(recording)]);
    }, allocate: true);
  }

  @override
  Future<void> removeTrack(int id, int slot) => _edit(id, (p, _) =>
      p.copy(tracks: p.tracks.where((t) => t.id != slot).toList()));

  @override
  Future<void> reorder(int id, List<int> expected, List<int> order) {
    final previous = List<int>.of(expected), requested = List<int>.of(order);
    return _edit(id, (p, _) {
      final byId = {for (final t in p.tracks) t.id: t};
      if (previous.length != p.tracks.length || requested.length != p.tracks.length ||
          previous.indexed.any((e) => e.$2 != p.tracks[e.$1].id) ||
          requested.toSet().length != requested.length || !requested.every(byId.containsKey)) {
        throw StateError('Playlist changed during reorder');
      }
      return p.copy(tracks: [for (final slot in requested) byId[slot]!]);
    });
  }

  @override
  Future<void> setCover(int id, Uint8List? png) {
    if (png != null) PersonalPlaylist.validatePng(png);
    final encoded = png == null ? null : base64Encode(png);
    return _edit(id, (p, _) => p.copy(cover: encoded, removeCover: encoded == null));
  }

  Future<void> _updateIdentity(PlaylistSnapshot Function(PlaylistSnapshot) update) =>
      _serialize(() async {
        _pendingIdentity.add(update);
        await _flushIdentity();
      });

  Future<void> _flushIdentity() async {
    if (_pendingIdentity.isEmpty) return;
    try {
      final before = await _load();
      final after = _pendingIdentity.fold(
        before, (snapshot, update) => update(snapshot),
      );
      final changed = jsonEncode(before.toJson()) != jsonEncode(after.toJson());
      if (changed) await _write(after);
      _pendingIdentity.clear();
      // Wake existing watchers even if repaired storage already matches.
      if (!changed && _identityErrorReported) _changes.add(null);
      _identityErrorReported = false;
    } catch (_) {
      // Report the first failure without putting watch-driven reads in a loop.
      if (!_identityErrorReported) {
        _identityErrorReported = true;
        _changes.add(null);
      }
      rethrow;
    }
  }

  Future<void> _identityUpdate(PlaylistTrack Function(PlaylistTrack) update) =>
      _updateIdentity((snapshot) => PlaylistSnapshot(
        nextId: snapshot.nextId,
        playlists: [
          for (final p in snapshot.playlists)
            p.copy(tracks: p.tracks.map(update).toList()),
        ],
      ));

  @override
  Future<void> reconcileIdentity(LibraryIdentity proof) => proof.kind != MusicKind.track
      ? Future.value() : _identityUpdate((t) => t.reconcile(proof));

  @override
  Future<void> invalidateIdentity(MusicKind kind, Set<String> valid,
      Set<String> contradicted) {
    if (kind != MusicKind.track) return Future.value();
    final anchors = Set<String>.of(valid), rejected = Set<String>.of(contradicted);
    return _identityUpdate((t) => t.invalidate(kind, anchors, rejected));
  }
}
