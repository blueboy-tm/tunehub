import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';

import '../../settings/application/provider_policy_controller.dart';
import '../domain/library_entry.dart';
import '../domain/local_track_reference.dart';
import '../domain/personal_playlist.dart';
import '../domain/playlist_repository.dart';
import 'saved_items_controller.dart';
import 'local_track_provider.dart';

final playlistRepositoryProvider = Provider<PlaylistRepository?>((ref) => null);
final playlistsProvider = StreamProvider<PlaylistSnapshot?>(
  (ref) =>
      ref.watch(playlistRepositoryProvider)?.watch() ??
      Stream<PlaylistSnapshot?>.value(null),
  retry: (_, _) => null,
);

final playlistsControllerProvider = Provider<PlaylistsController>(
  (ref) => PlaylistsController(ref),
);

class PlaylistsController {
  final Ref _ref;
  PlaylistsController(this._ref);

  PlaylistRepository get _repository =>
      _ref.read(playlistRepositoryProvider) ??
      (throw StateError('Playlist repository unavailable'));

  Future<int> create(String name) => _repository.create(name);
  Future<void> rename(int id, String name) => _repository.rename(id, name);
  Future<void> delete(int id) => _repository.delete(id);
  Future<void> removeTrack(int id, int slot) =>
      _repository.removeTrack(id, slot);
  Future<void> reorder(int id, List<int> expected, List<int> order) =>
      _repository.reorder(id, expected, order);
  Future<void> setCover(int id, Uint8List? png) =>
      _repository.setCover(id, png);

  Future<void> addTrack(
    int id,
    MusicItem item,
    LibraryReference expected, {
    String? preferredProvider,
    bool allowDuplicate = true,
  }) async {
    final policy = _ref.read(providerPolicyControllerProvider);
    final selected = savedItemReference(
      item,
      policy,
      preferredProvider: preferredProvider,
    );
    if (selected?.key != expected.key || item.kind != MusicKind.track) {
      throw StateError('Playlist reference is no longer selectable');
    }
    final repository = _repository;
    rememberCollectionTrackArtwork(_ref, item, expected);
    Future<void> save() => repository.addTrack(
      id,
      MusicItem(
        kind: item.kind,
        name: item.name,
        artists: item.artists,
        links: {expected.provider: expected.url},
      ),
      expected,
      enabled: expected.provider == localTrackProvider
          ? {...policy.enabled, localTrackProvider}
          : policy.enabled,
      allowDuplicate: allowDuplicate,
    );
    if (expected.provider == localTrackProvider) {
      final store = await _ref.read(localTrackStoreProvider.future);
      await store.serializeAssetMutation(() async {
        if (await store.mediaFor(expected.url) == null) {
          throw StateError('Local file is unavailable');
        }
        await save();
      });
    } else {
      await save();
    }
  }
}
