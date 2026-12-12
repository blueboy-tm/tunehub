import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_core/tunehub_core.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'artwork survives new metadata, disk restart and provider policy changes',
    () async {
      final dir = await Directory.systemTemp.createTemp('artwork-restart-');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/library.json';
      const direct = 'https://soundcloud.com/artist';
      const spotify = 'https://open.spotify.com/artist/profile';
      const first = 'https://example.test/small.jpg';
      const second = 'https://example.test/large.jpg';
      final older = <String, dynamic>{
        'artwork': {
          'Spotify': [
            {
              'url': second,
              'width': 640,
              'height': 640,
              'entity_url': spotify,
              'role': 'artistProfile',
            },
          ],
        },
      };
      final fresh = <String, dynamic>{
        'artwork': {
          'Spotify': [
            {
              'url': second,
              'width': 64,
              'entity_url': spotify,
              'role': 'artistProfile',
            },
          ],
          'SC': [
            {
              'url': first,
              'width': 100,
              'height': 100,
              'entity_url': direct,
              'role': 'artistProfile',
            },
          ],
        },
      };
      final selected = MusicItem(
        kind: MusicKind.artist,
        name: 'Artist',
        links: {'SC': direct, 'Spotify': spotify},
        source: preserveFields(older, fresh),
      );
      final repository = LocalRepository.file(path);
      await repository.writeDetail('selected', {
        'snapshot': {'item': selected.toJson()},
        'saved_ms': DateTime.now().millisecondsSinceEpoch,
      });
      final restored = LocalRepository.file(path);
      final app = Discovery(restored, MemoryIdentityCacheStore(), []);
      addTearDown(app.dispose);
      final row =
          (await restored.detail('selected'))!['snapshot']['item'] as Map;
      final persisted = MusicItem.fromRow(MusicKind.artist, Json.from(row));
      app.updateSettings(active: {'SC'}, order: ['SC', 'Spotify']);
      final projected = app.projectItem(persisted)!;
      expect((projected.source['artwork'] as Map).keys, ['SC']);
      app.updateSettings(active: {'SC', 'Spotify'});
      final best = selectArtwork(
        app.projectItem(persisted)!,
        app.priority,
        app.enabled,
        320,
        ArtworkContext.detail,
      ).first;
      expect(best['url'], second);
      expect(best['width'], 640);
      expect(best['height'], 640);
    },
  );
  test('proven single-provider detail art reprojects exact cached rows', () async {
    final dir = await Directory.systemTemp.createTemp('exact-art-restart-');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/library.json';
    const page = 'https://open.spotify.com/album/example';
    const tiny = 'https://example.test/tiny.jpg';
    const high = 'https://example.test/high.jpg';
    final old = MusicItem(kind: MusicKind.album, name: 'Release',
      links: {'Spotify': page}, source: {'artwork': {'Spotify': [
        {'url': tiny, 'width': 64, 'height': 64},
      ]}});
    final root = Hit(kind: 'albums', platform: 'Spotify', id: 'example',
      title: 'Release', url: page, artwork: [
        {'url': high, 'width': 640, 'height': 640},
      ]);
    final now = DateTime.now().millisecondsSinceEpoch;
    final repository = LocalRepository.file(path);
    await repository.writeDetail('exact', {
      'snapshot': {'item': old.toJson()},
      'saved_ms': now,
      'source_samples': {page: {'saved_ms': now, 'root': root.toJson(),
          'proven': true}},
    });
    final app = Discovery(LocalRepository.file(path), MemoryIdentityCacheStore(), []);
    addTearDown(app.dispose);
    await app.restore();
    List<Json> selected(MusicItem item) => selectArtwork(app.projectItem(item)!,
        app.priority, app.enabled, 256, ArtworkContext.thumbnail);
    expect(selected(old).first['url'], high);
    expect(app.projectItem(old)!.source['canonical_id'], isNull);
    final unrelated = MusicItem(kind: MusicKind.album, name: old.name,
      links: {'Spotify': 'https://open.spotify.com/album/other'},
      source: old.source);
    expect(selected(unrelated).first['url'], tiny);
    app.updateSettings(active: {'SC'});
    expect(app.projectItem(old), isNull);
    app.updateSettings(active: {'Spotify'});
    expect(selected(old).first['url'], high);
    await app.clearCached(const CacheSelection({CacheCategory.metadata},
        provider: 'Spotify'));
    expect(selected(old).first['url'], tiny);
    final restart = Discovery(LocalRepository.file(path), MemoryIdentityCacheStore(), []);
    addTearDown(restart.dispose);
    await restart.restore();
    expect(selectArtwork(restart.projectItem(old)!, restart.priority,
        restart.enabled, 256, ArtworkContext.thumbnail).first['url'], tiny);
  });

}
