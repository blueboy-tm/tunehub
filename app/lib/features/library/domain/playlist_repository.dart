import 'dart:typed_data';

import 'package:tunehub_core/tunehub_core.dart';

import 'library_entry.dart';
import 'personal_playlist.dart';

abstract interface class PlaylistRepository {
  Future<PlaylistSnapshot> read();
  Stream<PlaylistSnapshot> watch();
  Future<int> create(String name);
  Future<void> rename(int id, String name);
  Future<void> delete(int id);
  Future<void> addTrack(int id, MusicItem item, LibraryReference reference,
      {required Set<String> enabled, bool allowDuplicate = true});
  Future<void> removeTrack(int id, int slot);
  /// Reject a stale reorder rather than losing concurrently added tracks.
  Future<void> reorder(int id, List<int> expected, List<int> order);
  Future<void> setCover(int id, Uint8List? png);
  Future<void> reconcileIdentity(LibraryIdentity proof);
  Future<void> invalidateIdentity(MusicKind kind, Set<String> valid,
      Set<String> contradicted);
}
