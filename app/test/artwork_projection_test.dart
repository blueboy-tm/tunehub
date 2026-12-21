import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/features/library/application/library_dependencies.dart';
import 'package:tunehub_app/features/library/application/playlists_controller.dart';
import 'package:tunehub_app/features/library/data/file_playlist_repository.dart';
import 'package:tunehub_app/features/library/application/saved_items_controller.dart';
import 'package:tunehub_app/features/library/data/file_library_repository.dart';
import 'package:tunehub_app/features/library/domain/library_entry.dart';
import 'package:tunehub_app/features/settings/application/provider_policy_controller.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_core/tunehub_core.dart';

class _SoundCloudPolicy extends ProviderPolicyController {
  @override
  ProviderSelection build() => ProviderSelection(active: ['SC']);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final playlistOnly in [false, true]) {
    final destination = playlistOnly ? 'private playlist only' : 'Saved Tracks';
    test(
      'saving to $destination immediately shows only exact artwork',
      () async {
        final dir = await Directory.systemTemp.createTemp('saved-artwork-');
        addTearDown(() => dir.delete(recursive: true));
        final session = Discovery(
          LocalRepository.file('${dir.path}/cache.json'),
          MemoryIdentityCacheStore(),
          [],
        );
        addTearDown(session.dispose);
        session.updateSettings(active: {'SC'});
        final file = File('${dir.path}/personal-library.json');
        final repository = FileLibraryRepository(file);
        final playlistFile = File('${dir.path}/personal-playlists.json');
        final playlists = FilePlaylistRepository(playlistFile);
        final container = ProviderContainer(
          overrides: [
            discoveryProvider.overrideWithValue(session),
            libraryRepositoryProvider.overrideWithValue(repository),
            playlistRepositoryProvider.overrideWithValue(playlists),
            providerPolicyControllerProvider.overrideWith(
              _SoundCloudPolicy.new,
            ),
          ],
        );
        addTearDown(container.dispose);
        const page = 'https://soundcloud.com/fixture/song';
        const other = 'https://soundcloud.com/fixture/other';
        const cover = 'https://example.test/correct.jpg';
        const wrong = 'https://example.test/wrong.jpg';
        final item = MusicItem(
          kind: MusicKind.track,
          name: 'Same title',
          links: const {'SC': page},
          source: const {
            'artwork': {
              'SC': [
                {
                  'url': cover,
                  'provider': 'SC',
                  'entity_url': page,
                  'role': 'trackArtwork',
                },
                {
                  'url': wrong,
                  'provider': 'SC',
                  'entity_url': other,
                  'role': 'trackArtwork',
                },
              ],
            },
          },
        );
        final ref = LibraryReference(MusicKind.track, 'SC', page);
        final LibraryEntry saved;
        if (playlistOnly) {
          final controller = container.read(playlistsControllerProvider);
          final id = await controller.create('Private fixture playlist');
          await controller.addTrack(id, item, ref);
          saved = (await playlists.read()).find(id)!.tracks.single.entry;
          expect((await repository.read()).entryFor(ref), isNull);
        } else {
          await container
              .read(savedItemsControllerProvider.notifier)
              .setSaved(item, ref, saved: true);
          saved = (await repository.read()).entryFor(ref)!;
        }
        final projection = session.projectItem(saved.project({'SC'})!)!;
        expect(
          selectArtwork(
            projection,
            ['SC'],
            {'SC'},
            128,
            ArtworkContext.thumbnail,
          ).map((image) => image['url']),
          [cover],
        );
        final sameTitle = MusicItem(
          kind: MusicKind.track,
          name: item.name,
          links: const {'SC': other},
        );
        expect(
          artworkList(
            (session.projectItem(sameTitle)!.source['artwork'] as Map)['SC'],
          ),
          isEmpty,
        );
        expect(
          await (playlistOnly ? playlistFile : file).readAsString(),
          isNot(contains(cover)),
        );
        session.updateSettings(active: {});
        expect(session.projectItem(saved.project({'SC'})!), isNull);
        await session.repository.settled;
      },
    );
  }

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
      await restored.settled;
    },
  );
  test(
    'proven single-provider detail art reprojects exact cached rows',
    () async {
      final dir = await Directory.systemTemp.createTemp('exact-art-restart-');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/library.json';
      const page = 'https://open.spotify.com/album/example';
      const tiny = 'https://example.test/tiny.jpg';
      const high = 'https://example.test/high.jpg';
      final old = MusicItem(
        kind: MusicKind.album,
        name: 'Release',
        links: {'Spotify': page},
        source: {
          'artwork': {
            'Spotify': [
              {'url': tiny, 'width': 64, 'height': 64},
            ],
          },
        },
      );
      final root = Hit(
        kind: 'albums',
        platform: 'Spotify',
        id: 'example',
        title: 'Release',
        url: page,
        artwork: [
          {'url': high, 'width': 640, 'height': 640},
        ],
      );
      final now = DateTime.now().millisecondsSinceEpoch;
      final repository = LocalRepository.file(path);
      await repository.writeDetail('exact', {
        'snapshot': {'item': old.toJson()},
        'saved_ms': now,
        'source_samples': {
          page: {'saved_ms': now, 'root': root.toJson(), 'proven': true},
        },
      });
      final app = Discovery(
        LocalRepository.file(path),
        MemoryIdentityCacheStore(),
        [],
      );
      addTearDown(app.dispose);
      await app.restore();
      List<Json> selected(MusicItem item) => selectArtwork(
        app.projectItem(item)!,
        app.priority,
        app.enabled,
        256,
        ArtworkContext.thumbnail,
      );
      expect(selected(old).first['url'], high);
      expect(app.projectItem(old)!.source['canonical_id'], isNull);
      final unrelated = MusicItem(
        kind: MusicKind.album,
        name: old.name,
        links: {'Spotify': 'https://open.spotify.com/album/other'},
        source: old.source,
      );
      expect(selected(unrelated).first['url'], tiny);
      app.updateSettings(active: {'SC'});
      expect(app.projectItem(old), isNull);
      app.updateSettings(active: {'Spotify'});
      expect(selected(old).first['url'], high);
      await app.clearCached(
        const CacheSelection({CacheCategory.metadata}, provider: 'Spotify'),
      );
      expect(selected(old).first['url'], tiny);
      final restart = Discovery(
        LocalRepository.file(path),
        MemoryIdentityCacheStore(),
        [],
      );
      addTearDown(restart.dispose);
      await restart.restore();
      expect(
        selectArtwork(
          restart.projectItem(old)!,
          restart.priority,
          restart.enabled,
          256,
          ArtworkContext.thumbnail,
        ).first['url'],
        tiny,
      );
    },
  );
}
