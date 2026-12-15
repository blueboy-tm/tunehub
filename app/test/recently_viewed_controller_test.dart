import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/app/dependencies.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/discovery/application/discovery.dart';
import 'package:tunehub_app/features/history/application/recently_viewed_controller.dart';
import 'package:tunehub_core/tunehub_core.dart';

void main() {
  test('recent records refresh after a detail is opened and saved', () async {
    final repository = LocalRepository(MemoryIdentityCacheStore());
    final session = Discovery(repository, MemoryIdentityCacheStore(), []);
    final container = ProviderContainer(overrides: [
      discoveryProvider.overrideWithValue(session),
    ]);
    final subscription = container.listen(recentlyViewedProvider, (_, _) {});
    try {
      expect(await container.read(recentlyViewedRecordsProvider.future), isEmpty);
      final item = MusicItem(kind: MusicKind.artist, name: 'New artist',
          links: {'Spotify': 'https://open.spotify.com/artist/new'});
      final entry = session.open(item);
      await entry.load();
      await repository.settled;
      await container.pump();
      final rows = await container.read(recentlyViewedRecordsProvider.future);
      expect(rows.map((row) => row['name']), ['New artist']);
      await container.pump();
      expect(container.read(recentlyViewedProvider).requireValue.single.name, 'New artist');
    } finally {
      subscription.close();
      container.dispose();
      session.dispose();
    }
  });

  test('recent history projects provider policy without deleting saved rows', () async {
    final repository = LocalRepository(MemoryIdentityCacheStore());
    final session = Discovery(repository, MemoryIdentityCacheStore(), []);
    await repository.remember(Collection.recent, {
      'key': 'one', 'kind': 'track', 'name': 'One',
      'links': {'SC': 'https://soundcloud.com/fixture/one'},
    }, 'key');
    await repository.remember(Collection.recent, {
      'key': 'two', 'kind': 'track', 'name': 'Two',
      'links': {'YM': 'https://music.youtube.com/watch?v=two'},
    }, 'key');
    final container = ProviderContainer(overrides: [
      discoveryProvider.overrideWithValue(session),
    ]);
    final subscription = container.listen(recentlyViewedProvider, (_, _) {});
    try {
      final saved = await container.read(recentlyViewedRecordsProvider.future);
      await container.pump();
      expect(container.read(recentlyViewedProvider).requireValue.map((e) => e.name),
        unorderedEquals(['One', 'Two']));
      session.updateSettings(active: {'YM'});
      await container.pump();
      expect(container.read(recentlyViewedProvider).requireValue.map((e) => e.name),
        ['Two']);
      expect(container.read(recentlyViewedRecordsProvider).requireValue, same(saved));
      expect(await repository.list(Collection.recent), hasLength(2));
      session.updateSettings(active: {'YM', 'SC'});
      await container.pump();
      expect(container.read(recentlyViewedProvider).requireValue, hasLength(2));
      await repository.settled;
    } finally {
      subscription.close();
      container.dispose();
      session.dispose();
    }
  });
}
