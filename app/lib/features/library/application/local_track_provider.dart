import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:tunehub_core/tunehub_core.dart';

import '../data/local_track_store.dart';

Future<LocalTrackStore> appLocalTrackStore() async {
  final support = await getApplicationSupportDirectory();
  return LocalTrackStore(Directory('${support.path}/imported-audio'));
}

final localTrackStoreProvider = FutureProvider<LocalTrackStore>(
  (ref) => appLocalTrackStore(),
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
