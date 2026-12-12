import 'package:tunehub_core/tunehub_core.dart';

Future<void> main(List<String> args) async {
  if (args.length != 3 ||
      !MusicKind.values.any((kind) => kind.name == args.first)) {
    print(
      'Usage: dart run example/identity_first.dart artist|album|track '
      '"query" "verified provider URL"',
    );
    return;
  }

  final kind = MusicKind.values.byName(args.first);
  final engine = UnifiedMusicSearch();
  try {
    final search = await engine.search(args[1]);
    final selected =
        search
            .items(kind)
            .where((item) => item.links.containsValue(args[2]))
            .toList();
    if (selected.length != 1) {
      print('Expected one result for that provider URL.');
      print(search.providers);
      return;
    }

    final identity = await engine.resolveIdentity(selected.single);
    print(identity.links);
    await for (final snapshot in engine.fetchCatalogStream(identity)) {
      print(
        '${snapshot.stage}: ${snapshot.albums.length} releases, '
        '${snapshot.tracks.length} tracks',
      );
      if (snapshot.stage == 'complete') print(snapshot.providers);
    }
  } finally {
    engine.close();
  }
}
