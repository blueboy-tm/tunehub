import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';

import '../../settings/application/provider_policy_controller.dart';
import '../domain/custom_cover.dart';
import '../domain/library_entry.dart';
import '../domain/library_repository.dart';
import 'library_dependencies.dart';
import 'saved_items_controller.dart';

final libraryEditorProvider =
    NotifierProvider<LibraryEditor, bool>(LibraryEditor.new);

class LibraryEditor extends Notifier<bool> {
  @override
  bool build() => false;

  Future<void> _edit(Future<void> Function(LibraryEditingRepository) work) async {
    if (state) throw StateError('Library edit already running');
    final repository = ref.read(libraryRepositoryProvider);
    if (repository is! LibraryEditingRepository) {
      throw StateError('Library editing unavailable');
    }
    state = true;
    try {
      await work(repository as LibraryEditingRepository);
    } finally {
      if (ref.mounted) state = false;
    }
  }

  Future<void> setCover(LibraryEntry entry, Uint8List? png) => _edit(
      (repository) => repository.setCover(entry.id, entry.referenceKeys, png));

  Future<void> remove(LibraryEntry entry) => _edit((repository) async {
    await repository.removeVisibleEntry(entry.id, entry.referenceKeys);
  });
}

/// Use the actual selected page and only durable verified aliases. A possible
/// row may have its own explicit save but cannot borrow another recording's art.
CustomCover? personalCoverFor(LibrarySnapshot? snapshot, LibraryReference? reference) {
  if (snapshot == null || reference == null || reference.kind == MusicKind.artist) {
    return null;
  }
  final entry = snapshot.entryFor(reference);
  if (entry == null || entry.referenceUnavailable) return null;
  return snapshot.coverFor(entry);
}

final personalCoverProvider = Provider.autoDispose.family<CustomCover?, (MusicItem, String?)>((ref, input) {
  final (item, preferredProvider) = input;
  if (item.kind == MusicKind.artist || ref.watch(libraryRepositoryProvider) == null) {
    return null;
  }
  final reference = savedItemReference(item, ref.watch(providerPolicyControllerProvider),
      preferredProvider: preferredProvider);
  return ref.watch(librarySnapshotProvider.select((state) =>
      personalCoverFor(state.asData?.value, reference)));
});
