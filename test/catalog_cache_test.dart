import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:tunehub_core/identity_file_store.dart';
import 'package:tunehub_core/tunehub_core.dart';

void main() {
  test(
    'Catalog cache restores display rows from a separate store instance',
    () async {
      final folder = await Directory.systemTemp.createTemp(
        'ums-catalog-cache-',
      );
      addTearDown(() => folder.delete(recursive: true));
      final path = '${folder.path}/catalog.json';
      final item = MusicItem(kind: MusicKind.artist, name: 'Reza Pishro');
      const root = Hit(
        kind: 'artists',
        platform: 'Spotify',
        id: '0u4qrFczDmAsJesHPgbnru',
        title: 'Reza Pishro',
        url: 'https://open.spotify.com/artist/0u4qrFczDmAsJesHPgbnru',
        rank: 0,
      );
      final identity = ResolvedIdentity(
        item,
        [ResolvedPage(SourceDetail(root), 'selected_page')],
        {},
        {},
        0,
      );
      final snapshot = ResolvedCatalog(
        identity,
        {},
        {
          'Spotify': {'status': 'partial'},
        },
        {
          'tracks': [
            {
              'name': 'Fixture',
              'links': {'YM': 'https://music.youtube.com/watch?v=LQEPEEQWRWc'},
              'internal': 'excluded',
            },
          ],
        },
        const DetailOptions(),
        1,
        'complete',
      );
      final writer = CatalogSnapshotCache(FileIdentityCacheStore(path));
      await writer.write(snapshot);

      final reader = CatalogSnapshotCache(FileIdentityCacheStore(path));
      final cached = (await reader.read(identity))!;
      expect(cached.isStale, false);
      expect(cached.providerStatuses, {'Spotify': 'partial'});
      expect(cached.items(MusicKind.track).single.name, 'Fixture');
      expect(
        cached.items(MusicKind.track).single.source,
        isNot(contains('internal')),
      );
      expect(
        await reader.read(
          identity,
          options: const DetailOptions(trackLimit: 200),
        ),
        isNull,
      );
      final file = File(path);
      final contents = jsonDecode(await file.readAsString()) as Map;
      final entry = contents.values.single as Map;
      entry['saved_ms'] =
          DateTime.now()
              .subtract(const Duration(hours: 1))
              .millisecondsSinceEpoch;
      await file.writeAsString(jsonEncode(contents));
      expect((await reader.read(identity))!.isStale, true);
      entry['saved_ms'] =
          DateTime.now()
              .subtract(const Duration(days: 2))
              .millisecondsSinceEpoch;
      await file.writeAsString(jsonEncode(contents));
      expect(await reader.read(identity), isNull);
      await file.writeAsString('invalid JSON');
      expect(await reader.read(identity), isNull);
    },
  );
}
