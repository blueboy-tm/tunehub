import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:tunehub_core/tunehub_core.dart';

import '../data/local_track_store.dart';

Future<LocalTrackStore> appLocalTrackStore() async {
  final support = await getApplicationSupportDirectory();
  return LocalTrackStore(Directory('${support.path}/imported-audio'));
}

Future<LocalTrackStore>? _foregroundStore;
Future<LocalTrackStore> _openForegroundStore() async {
  final store = await appLocalTrackStore();
  await store.recoverStaging();
  return store;
}

final localTrackStoreProvider = FutureProvider<LocalTrackStore>(
  (ref) => _foregroundStore ??= _openForegroundStore().catchError((
    Object error,
    StackTrace stack,
  ) {
    _foregroundStore = null;
    Error.throwWithStackTrace(error, stack);
  }),
);

final localTrackArtworkProvider = FutureProvider.autoDispose
    .family<File?, String>(
      (ref, reference) async => (await ref.watch(
        localTrackStoreProvider.future,
      )).artworkFor(reference),
    );

final localTrackTagsProvider = FutureProvider.autoDispose.family<Json?, String>(
  (ref, reference) async =>
      (await ref.watch(localTrackStoreProvider.future)).tagsFor(reference),
);
