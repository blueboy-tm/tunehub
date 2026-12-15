import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/features/discovery/domain/detail_facts.dart';

void main() {
  test('local catalog filter uses case, diacritics, Persian variants and credits', () {
    final item = MusicItem(kind: MusicKind.track, name: 'Café شب',
      artists: ['علي كاظمي'], links: {'YM': 'active'},
      source: {'source_rows': {'active': {'album_name': 'Night Session'}}});
    expect(matchesLoadedCatalog(item, 'CAFE', {'YM'}), isTrue);
    expect(matchesLoadedCatalog(item, 'علی کاظمی', {'YM'}), isTrue);
    expect(matchesLoadedCatalog(item, 'session café', {'YM'}), isTrue);
    expect(matchesLoadedCatalog(item, 'session', {'Spotify'}), isFalse);
    expect(matchesLoadedCatalog(item, 'missing', {'YM'}), isFalse);
    expect(matchesLoadedCatalog(item, '', {'YM'}), isTrue);
  });

  test('facts cannot borrow metadata from disabled sources or other editions', () {
    final item = MusicItem(kind: MusicKind.track, name: 'Selected',
      links: {'YM': 'chosen', 'Spotify': 'disabled'});
    final facts = DetailFacts.read(item, {
      'YM:other': {'url': 'alternate', 'duration_ms': 90000, 'isrc': 'wrong'},
      'YM:chosen': {'url': 'chosen', 'duration_ms': 123000, 'release_date': '2024-05',
        'isrc': 'EXACT'},
      'Spotify:disabled': {'url': 'disabled', 'duration_ms': 999000},
    }, ['Spotify', 'YM'], {'YM'});
    expect(facts.durationMs, 123000);
    expect(facts.date, '2024-05');
    expect(facts.isrc, 'EXACT');
    expect(facts.trackCount, isNull);
  });

  test('reported count remains distinct from loaded rows and missing facts', () {
    final album = MusicItem(kind: MusicKind.album, name: 'Release',
      links: {'Spotify': 'exact'});
    final facts = DetailFacts.read(album, {
      'Spotify:exact': {'url': 'exact', 'metadata': {'totalTracks': 12},
          'items': [{'name': 'Only loaded track'}], 'duration_ms': 0,
          'year': 'unknown'},
    }, ['Spotify'], {'Spotify'});
    expect(facts.trackCount, 12);
    expect(facts.durationMs, isNull);
    expect(facts.date, isNull);
    expect(DetailFacts.read(album, null, ['Spotify'], {'Spotify'}).trackCount, isNull);
  });
}
