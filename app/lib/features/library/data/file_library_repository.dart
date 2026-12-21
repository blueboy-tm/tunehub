import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:tunehub_core/tunehub_core.dart';

import '../domain/custom_cover.dart';
import '../domain/library_entry.dart';
import '../domain/library_repository.dart';

/// One instance per process/file. Unlike discovery caches, never evicts data.
/// Serialize operations and replace the document only after a staged write.
class FileLibraryRepository implements LibraryRepository, LibraryEditingRepository {
  final File file;
  final DateTime Function() _clock;
  Future<void> _pending = Future.value();
  final LibraryIdentity? Function(LibraryReference reference)? identityFor;
  // These transformations are ordered with reads and user edits. If storage
  // is unavailable, keep the pending evidence rather than serving stale aliases.
  final _pendingIdentity = <LibrarySnapshot Function(LibrarySnapshot)>[];
  bool _identityErrorReported = false;
  final _changes = StreamController<void>.broadcast();

  FileLibraryRepository(this.file, {DateTime Function()? clock, this.identityFor})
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

  Future<LibrarySnapshot> _load() async {
    // Read directly so inaccessible storage isn't mistaken for a missing file.
    try {
      final raw = jsonDecode(await file.readAsString());
      return LibrarySnapshot.fromJson(Json.from(raw as Map));
    } on PathNotFoundException {
      return LibrarySnapshot();
    } on FormatException {
      throw const FormatException('Invalid or unsupported personal library');
    } on TypeError {
      throw const FormatException('Invalid or unsupported personal library');
    } on ArgumentError {
      throw const FormatException('Invalid or unsupported personal library');
    }
  }

  Future<void> _write(LibrarySnapshot snapshot) async {
    await file.parent.create(recursive: true);
    final temp = await file.parent.createTemp('.personal-library-write-');
    try {
      final staged = File('${temp.path}${Platform.pathSeparator}library.json');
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
  Future<LibrarySnapshot> read() => _enqueue(_load);

  @override
  Stream<LibrarySnapshot> watch() => Stream.multi((controller) {
    var active = true;
    void refresh() {
      unawaited(read().then<void>((snapshot) {
        if (active) controller.add(snapshot);
      }, onError: (Object error, StackTrace stack) {
        if (active) controller.addError(error, stack);
      }));
    }
    // Subscribe before enqueueing the initial read, so no committed update
    // can fall in the gap between initial load and subscription.
    final subscription = _changes.stream.listen((_) => refresh());
    controller.onCancel = () async {
      active = false;
      await subscription.cancel();
    };
    refresh();
  });

  @override
  Future<LibraryEntry> save(MusicItem item, String provider,
      {required Set<String> enabled}) {
    final link = item.links[provider];
    if (link == null || !enabled.contains(provider)) {
      throw ArgumentError('A selected enabled reference is required');
    }
    final reference = LibraryReference(item.kind, provider, link);
    final name = item.name;
    final artists = List<String>.of(item.artists);
    // Capture the registry proof synchronously, preserving order with its
    // reconciliation/invalidation callbacks. Never use item.source as proof.
    final proof = identityFor?.call(reference);
    return _enqueue(() async {
      final before = await _load();
      final existing = before.savedEntries
          .where((entry) => entry.reference.key == reference.key).firstOrNull;
      final knownMember = before.identityFor(reference)?.members
          .where((m) => m.reference.key == reference.key).firstOrNull;
      final entry = existing ?? LibraryEntry(id: before.nextId, reference: reference,
          name: name, artists: artists, addedAt: _clock(), nativeId: knownMember?.nativeId);
      var snapshot = existing != null ? before : LibrarySnapshot(
          nextId: before.nextId + 1, entries: [...before.savedEntries, entry],
          identities: before.identities);
      if (proof != null && proof.contains(reference)) {
        snapshot = snapshot.reconcile(proof);
      }
      if (!identical(snapshot, before)) await _write(snapshot);
      return snapshot.entryFor(reference)!;
    });
  }

  Future<void> _updateIdentity(LibrarySnapshot Function(LibrarySnapshot) update) =>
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

  @override
  Future<void> reconcileIdentity(LibraryIdentity identity) =>
      _updateIdentity((snapshot) => snapshot.reconcile(identity));

  @override
  Future<void> invalidateIdentity(MusicKind kind, Set<String> valid,
      Set<String> contradicted) {
    final anchors = Set<String>.of(valid);
    final rejected = Set<String>.of(contradicted);
    return _updateIdentity((snapshot) => snapshot.invalidate(kind, anchors, rejected));
  }

  LibraryEntry _visibleEntry(LibrarySnapshot snapshot, int id, Set<String> keys) {
    final selected = snapshot.entries.where((e) => e.id == id).firstOrNull;
    if (selected == null || selected.referenceKeys.length != keys.length ||
        !selected.referenceKeys.containsAll(keys)) {
      throw StateError('Saved item changed during editing');
    }
    return selected;
  }

  @override
  Future<bool> removeVisibleEntry(int id, Set<String> expectedKeys) {
    final keys = Set<String>.of(expectedKeys);
    return _enqueue(() async {
      final snapshot = await _load();
      return _remove(snapshot, _visibleEntry(snapshot, id, keys));
    });
  }

  @override
  Future<void> setCover(int id, Set<String> expectedKeys, Uint8List? png) {
    final keys = Set<String>.of(expectedKeys);
    final cover = png == null ? null : CustomCover.fromBytes(png);
    return _enqueue(() async {
      final before = await _load();
      final selected = _visibleEntry(before, id, keys);
      if (selected.reference.kind == MusicKind.artist) {
        throw StateError('Artist covers are not supported');
      }
      final group = before.identityFor(selected.reference);
      final next = [for (final entry in before.savedEntries)
        if (entry.id == selected.id)
          entry.withCover(cover)
        else if (cover == null && group?.contains(entry.reference) == true)
          entry.withCover(null)
        else entry,
      ];
      await _write(LibrarySnapshot(nextId: before.nextId, entries: next,
          identities: before.identities));
    });
  }

  Future<bool> _remove(LibrarySnapshot snapshot, LibraryEntry? selected) async {
    if (selected == null) return false;
    final group = snapshot.identityFor(selected.reference);
    final remaining = snapshot.savedEntries.where((entry) =>
        entry.id != selected.id && group?.contains(entry.reference) != true).toList();
    await _write(LibrarySnapshot(nextId: snapshot.nextId, entries: remaining,
        identities: snapshot.identities.where((g) => g != group).toList()));
    return true;
  }

  @override
  Future<bool> remove(int id) => _enqueue(() async {
    final snapshot = await _load();
    return _remove(snapshot,
        snapshot.savedEntries.where((entry) => entry.id == id).firstOrNull);
  });

  @override
  Future<bool> removeReference(LibraryReference reference) => _enqueue(() async {
    final snapshot = await _load();
    final selected = snapshot.entryFor(reference);
    if (selected?.referenceUnavailable == true) {
      throw StateError('Library reference is no longer the saved entity');
    }
    return _remove(snapshot, selected);
  });
}
