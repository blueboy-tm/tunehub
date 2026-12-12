import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/cache/application/cache_controller.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_core/tunehub_core.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('detail invalidation is scoped and preserves unrelated entries', () {
    final session = Discovery(LocalRepository(MemoryIdentityCacheStore()),
        MemoryIdentityCacheStore(), []);
    addTearDown(session.dispose);
    final first = session.entryFor(MusicItem(
      kind: MusicKind.track, name: 'First',
      links: {'YM': 'https://music.youtube.com/watch?v=one',
        'Spotify': 'https://open.spotify.com/track/one'},
    ));
    final second = session.entryFor(MusicItem(
      kind: MusicKind.track, name: 'Second',
      links: {'YM': 'https://music.youtube.com/watch?v=two'},
    ));
    first.snapshot = {'item': first.item.toJson()};
    second.snapshot = {'item': second.item.toJson()};
    final originalSecond = second.snapshot;
    final selection = CacheSelection(
      {CacheCategory.catalog}, provider: 'Spotify', item: first.item,
    );
    first.applyCacheSelection(selection);
    second.applyCacheSelection(selection);
    expect(first.snapshot?['item']['links'],
      {'YM': 'https://music.youtube.com/watch?v=one'});
    expect(second.snapshot, same(originalSecond));
    first.applyCacheSelection(CacheSelection({CacheCategory.catalog}));
    expect(first.snapshot, isNull);
  });

  test('cache limits controller persists bounded settings', () async {
    final originalLimit = PaintingBinding.instance.imageCache.maximumSizeBytes;
    final repository = LocalRepository(MemoryIdentityCacheStore());
    final session = Discovery(repository, MemoryIdentityCacheStore(), []);
    final container = ProviderContainer(overrides: [
      discoveryProvider.overrideWithValue(session),
    ]);
    final subscription = container.listen(cacheLimitsProvider, (_, _) {});
    try {
      final controller = container.read(cacheControllerProvider);
      controller.setSearchLimit(999);
      controller.setArtworkLimit(1);
      expect(container.read(cacheLimitsProvider), (search: 256, artworkMiB: 8));
      await repository.settled;
      expect(await repository.read(Collection.settings, 'search_cache'),
        {'entries': 256});
      expect(await repository.read(Collection.settings, 'artwork'),
        {'memory_mib': 8});
    } finally {
      subscription.close();
      container.dispose();
      session.dispose();
      PaintingBinding.instance.imageCache.maximumSizeBytes = originalLimit;
    }
  });
}
