import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/core/storage/local_repository.dart';
import 'package:tunehub_core/tunehub_core.dart';

void main() {
  test('queued writes retain order and separate preferences from metadata', () async {
    final cache = MemoryIdentityCacheStore();
    final preferences = MemoryIdentityCacheStore();
    final repository = LocalRepository(cache, preferences: preferences);
    await Future.wait([
      repository.write(Collection.settings, 'test', {'value': 1}),
      repository.write(Collection.settings, 'test', {'value': 2}),
      repository.remember(Collection.history, {'query': 'a'}, 'query'),
      repository.remember(Collection.history, {'query': 'b'}, 'query'),
      repository.remember(Collection.history, {'query': 'a'}, 'query'),
    ]);
    expect((await repository.read(Collection.settings, 'test'))?['value'], 2);
    expect(await cache.read('v1:settings:test'), isNull);
    expect((await repository.list(Collection.history)).map((row) => row['query']), ['a', 'b']);
  });
}
