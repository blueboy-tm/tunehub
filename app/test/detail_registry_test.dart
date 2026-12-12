import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/features/discovery/application/detail_registry.dart';

void main() {
  test('reuses entries and protects active details during eviction', () {
    final disposed = <String>[];
    final registry = DetailRegistry<String>(
      capacity: 2,
      canEvict: (value) => value != 'active',
      onEvict: (key, value) => disposed.add(key),
    );
    registry.obtain('a', () => 'active');
    registry.obtain('b', () => 'idle');
    expect(registry.obtain('a', () => throw StateError('duplicate')), 'active');
    registry.obtain('c', () => 'new');
    expect(disposed, ['b']);
    expect(registry.containsKey('a'), isTrue);
    expect(registry.containsKey('c'), isTrue);
  });
}
