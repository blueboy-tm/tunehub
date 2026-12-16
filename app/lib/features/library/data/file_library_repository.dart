import 'dart:convert';
import 'dart:io';

import 'package:tunehub_core/tunehub_core.dart';

import '../domain/library_entry.dart';
import '../domain/library_repository.dart';

/// One instance per process/file. Unlike discovery caches, never evicts data.
/// Serialize operations and replace the document only after a staged write.
class FileLibraryRepository implements LibraryRepository {
  final File file;
  final DateTime Function() _clock;
  Future<void> _pending = Future.value();
  final LibraryIdentity? Function(LibraryReference reference)? identityFor;
  bool _identityWriteFailed = false;

  FileLibraryRepository(this.file, {DateTime Function()? clock, this.identityFor})
      : _clock = clock ?? DateTime.now;

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final operation = _pending.then((_) => action());
    _pending = operation.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return operation;
  }

  Future<LibrarySnapshot> _load() async {
    if (_identityWriteFailed) {
      throw StateError('Personal library identity update failed');
    }
    if (!await file.exists()) return LibrarySnapshot();
    try {
      final raw = jsonDecode(await file.readAsString());
      return LibrarySnapshot.fromJson(Json.from(raw as Map));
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
      await temp.delete(recursive: true);
    }
  }

  @override
  Future<LibrarySnapshot> read() => _enqueue(_load);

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
      _enqueue(() async {
        try {
          final before = await _load();
          final after = update(before);
          if (jsonEncode(before.toJson()) != jsonEncode(after.toJson())) {
            await _write(after);
          }
        } catch (_) {
          // Do not continue to project stale identities in this process if a
          // durable invalidation could not be committed.
          _identityWriteFailed = true;
          rethrow;
        }
      });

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

  @override
  Future<bool> remove(int id) => _enqueue(() async {
    final snapshot = await _load();
    final selected = snapshot.savedEntries.where((entry) => entry.id == id).firstOrNull;
    if (selected == null) return false;
    final group = snapshot.identityFor(selected.reference);
    final remaining = snapshot.savedEntries.where((entry) =>
        entry.id != id && group?.contains(entry.reference) != true).toList();
    await _write(LibrarySnapshot(nextId: snapshot.nextId, entries: remaining,
        identities: snapshot.identities.where((g) => g != group).toList()));
    return true;
  });
}
