import 'dart:typed_data';

import 'package:tunehub_core/tunehub_core.dart';

import 'library_entry.dart';

abstract interface class LibraryRepository {
  Future<LibrarySnapshot> read();

  /// Initial snapshot and subsequent committed changes, including identity.
  Stream<LibrarySnapshot> watch();

  /// Save an explicit enabled provider page. Duplicate saves retain ID/time.
  Future<LibraryEntry> save(MusicItem item, String provider,
      {required Set<String> enabled});

  /// Reconcile only trusted identity-registry evidence, never a search row.
  Future<void> reconcileIdentity(LibraryIdentity identity);

  Future<void> invalidateIdentity(MusicKind kind, Set<String> valid,
      Set<String> contradicted);

  /// Remove all explicit saves represented by the selected visible entry.
  Future<bool> remove(int id);

  /// Resolve the exact reference against the latest durable group atomically.
  Future<bool> removeReference(LibraryReference reference);
}

/// Optional capability for personal cover edits on the current visible save.
/// Exact group keys are rechecked at the durable write boundary.
abstract interface class LibraryEditingRepository {
  Future<void> setCover(int id, Set<String> expectedKeys, Uint8List? png);
  Future<bool> removeVisibleEntry(int id, Set<String> expectedKeys);
}
