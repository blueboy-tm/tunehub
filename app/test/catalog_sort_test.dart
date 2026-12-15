import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_app/shared/domain/catalog_sort.dart';
import 'package:tunehub_app/shared/application/sort_preferences.dart';

MusicItem track(String name, {int? duration, String? date, String? id,
    Map<String, String>? links, Map<String, dynamic>? source}) => MusicItem(
  kind: MusicKind.track, name: name,
  links: links ?? {'YM': 'https://example.test/${id ?? name}'},
  source: source ?? {
    if (duration != null) 'duration_ms': duration,
    if (date != null) 'release_date': date,
  },
);

List<CatalogSortRow> rows(List<MusicItem> items) =>
    catalogSortRows(items, (item) => item.links.values.first);

List<String> names(List<CatalogSortRow> rows) =>
    rows.map((row) => row.item.name).toList();

void main() {
  test('numeric unknowns last in either direction and stable ties', () {
    final original = rows([track('Unknown'), track('Long', duration: 200),
      track('Short', duration: 20), track('Tie', duration: 20),
      track('Zero', duration: 0)]);
    expect(names(sortCatalog(original, MusicSort.durationAsc)),
        ['Short', 'Tie', 'Long', 'Unknown', 'Zero']);
    expect(names(sortCatalog(original, MusicSort.durationDesc)),
        ['Long', 'Short', 'Tie', 'Unknown', 'Zero']);
    expect(names(sortCatalog(original, MusicSort.original)), names(original));
  });

  test('partial ISO dates preserve precision and invalid dates are unknown', () {
    expect(releaseSortDate('2024'), '2024');
    expect(releaseSortDate('2024-02'), '2024-02');
    expect(releaseSortDate('2024-02-29'), '2024-02-29');
    expect(releaseSortDate('2023-02-29'), isNull);
    expect(releaseSortDate('2024-13'), isNull);
    final original = rows([track('Month', date: '2024-02'),
      track('Year', date: '2024'), track('Day', date: '2024-02-29'),
      track('Unknown', date: 'invalid'), track('Old', date: '2020')]);
    expect(names(sortCatalog(original, MusicSort.dateAsc)),
        ['Old', 'Year', 'Month', 'Day', 'Unknown']);
    expect(names(sortCatalog(original, MusicSort.dateDesc)),
        ['Day', 'Month', 'Year', 'Old', 'Unknown']);
  });

  test('titles use deterministic Unicode case and Persian variants, not merging', () {
    final original = rows([track('Z'), track('a'), track('A', id: 'upper'),
      track('كتاب'), track('کتاب', id: 'persian')]);
    expect(names(sortCatalog(original, MusicSort.titleAsc)),
        ['a', 'A', 'Z', 'كتاب', 'کتاب']);
    expect(sortText('ي ك'), sortText('ی ک'));
  });

  test('metadata uses exact active source, unknown if facts only disabled', () {
    final item = track('Song', links: {'YM': 'active'}, source: {
      'duration_ms': 999,
      'source_rows': {
        'disabled': {'duration_ms': 900},
        'active': {'duration_ms': 150},
      },
    });
    expect(musicSortValue(item, SortField.duration), 150);
    final unknown = track('Unknown', links: {'YM': 'active'}, source: {
      'duration_ms': 999, 'source_rows': {'disabled': {'duration_ms': 900}},
    });
    expect(musicSortValue(unknown, SortField.duration), isNull);
    final artist = MusicItem(kind: MusicKind.artist, name: 'Artist',
        links: {'YM': 'active'}, source: {'duration_ms': 300});
    expect(musicSortValue(artist, SortField.duration), isNull);
    expect(availableMusicSorts([artist, unknown], {SortField.duration}),
        [MusicSort.original]);
  });

  test('album occurrences keep native positions and original order', () {
    final a = track('Z', id: 'a'), b = track('A', id: 'b');
    final original = rows([a, b, a]);
    final sorted = sortCatalog(original, MusicSort.titleAsc);
    expect(sorted.map((row) => row.nativeIndex), [1, 0, 2]);
    expect(sorted.map((row) => row.id).toSet(), hasLength(3));
    expect(names(sortCatalog(original, MusicSort.original)), ['Z', 'A', 'Z']);
  });

  test('defer moves while busy, append fresh rows and apply removals now', () {
    final projection = CatalogSortProjection();
    final first = rows([track('B'), track('D')]);
    expect(names(projection.project('view', first, MusicSort.titleAsc)), ['B', 'D']);
    projection.busy = true;
    final updated = rows([track('D'), track('A'), track('C')]);
    expect(names(projection.project('view', updated, MusicSort.titleAsc)),
        ['D', 'A', 'C']);
    expect(projection.pending, isTrue);
    projection.busy = false;
    expect(names(projection.project('view', updated, MusicSort.titleAsc)),
        ['A', 'C', 'D']);
  });

  test('native order updates also defer until the gesture is idle', () {
    final projection = CatalogSortProjection();
    final initial = rows([track('B'), track('D')]);
    projection.project('album', initial, MusicSort.original);
    projection.busy = true;
    final updated = rows([track('A'), track('B'), track('D')]);
    expect(names(projection.project('album', updated, MusicSort.original)),
        ['B', 'D', 'A']);
    projection.busy = false;
    expect(names(projection.project('album', updated, MusicSort.original)),
        ['A', 'B', 'D']);
  });

  test('history sort and isolated session preferences', () {
    expect(sortHistoryQueries(['z', 'A', 'b'], MusicSort.titleAsc), ['A', 'b', 'z']);
    expect(sortHistoryQueries(['z', 'A', 'b'], MusicSort.original), ['z', 'A', 'b']);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final prefs = container.read(sortPreferencesProvider.notifier);
    prefs.select('search', MusicSort.titleAsc);
    prefs.select('album', MusicSort.durationDesc);
    expect(container.read(sortPreferencesProvider)['search'], MusicSort.titleAsc);
    expect(container.read(sortPreferencesProvider)['album'], MusicSort.durationDesc);
  });
}
