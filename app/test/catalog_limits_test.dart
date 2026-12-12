import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/features/discovery/domain/catalog_limits.dart';

void main() {
  test('restores and expands limits without exceeding bounds', () {
    final initial = CatalogLimits.restore(null);
    expect(initial.trackLimit, 100);
    expect(initial.albumLimit, 30);
    final expanded = CatalogLimits.expand(initial);
    expect(expanded.trackLimit, 200);
    expect(expanded.albumLimit, 60);
    final max = CatalogLimits.expand(const DetailOptions(
      trackLimit: 499, albumLimit: 199, expandAlbums: 99,
    ));
    expect(max.trackLimit, 500);
    expect(max.albumLimit, 200);
    expect(max.expandAlbums, 100);
  });

  test('album expansion requires a full page; disabled providers block expansion', () {
    bool available(MusicKind kind, int count, {bool enabled = true}) =>
        CatalogLimits.canExpand(
          kind: kind, limits: CatalogLimits.restore(null),
          hasSnapshot: true, hasEnabledProviders: enabled,
          trackCount: () => count,
        );
    expect(available(MusicKind.album, 99), isFalse);
    expect(available(MusicKind.album, 100), isTrue);
    expect(available(MusicKind.artist, 0), isTrue);
    expect(available(MusicKind.artist, 0, enabled: false), isFalse);
    expect(available(MusicKind.track, 100), isFalse);
  });
}
