import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_app/features/cache/data/cache_storage_service.dart';
import 'package:tunehub_app/features/cache/domain/cache_selection.dart';

void main() {
  test('provider-specific cache clear preserves other providers and preferences', () async {
    final store = MemoryIdentityCacheStore();
    final identities = MemoryIdentityCacheStore();
    final repository = LocalRepository(store);
    final service = CacheStorageService(repository, identities);
    final links = {'YM': 'ym:fixture', 'Spotify': 'spotify:fixture'};
    await repository.write(Collection.settings, 'providers', {'enabled': ['YM']});
    await repository.write(Collection.entity, 'fixture', {
      'kind': 'track', 'name': 'Fixture', 'links': links,
    });
    await repository.write(Collection.catalog, 'fixture', {
      'snapshot': {'item': {'kind': 'track', 'name': 'Fixture', 'links': links}},
      'policy': 'YM,Spotify',
    });
    final before = await service.usage(searchEntries: () => 3);
    expect(before[CacheCategory.search]!.entries, 3);
    expect(before[CacheCategory.catalog]!.entries, 1);
    await service.clearDetails(
      CacheSelection({CacheCategory.catalog, CacheCategory.metadata}, provider: 'Spotify'),
      freshness: const Duration(minutes: 15),
    );
    final row = await repository.read(Collection.catalog, 'fixture');
    expect(row?['snapshot']['item']['links'], {'YM': 'ym:fixture'});
    expect(row?['policy'], 'YM');
    expect((await repository.read(Collection.entity, 'fixture'))?['links'],
      {'YM': 'ym:fixture'});
    expect(await repository.read(Collection.settings, 'providers'), {'enabled': ['YM']});
  });
}
