import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/features/discovery/domain/row_reconciliation.dart';

void main() {
  test('authoritative artist updates preserve slots without retaining duplicates', () {
    Map<String, dynamic> row(String id, Map<String, String> links) => {
      'name': id, 'kind': 'track', 'links': links, 'presentation_id': id,
    };
    final before = [row('first', {'YM': 'one'}), row('second', {'Spotify': 'two'})];
    final after = reconcileRows(before, [
      row('new', {'SC': 'three'}),
      row('combined', {'YM': 'one', 'Spotify': 'two'}),
    ], authoritative: true, preserveOrder: true);
    expect(after.map((r) => r['name']), ['combined', 'new']);
    expect(after.first['presentation_id'], 'first');
    expect(after.first['links'], {'YM': 'one', 'Spotify': 'two'});
  });
  test('ordered insertion keeps existing presentation identities', () {
    Map<String, dynamic> track(String id) => {
      'kind': 'track', 'name': id,
      'links': {'YM': 'https://example.test/$id'},
      'presentation_id': id,
    };
    final before = [track('a'), track('c')];
    final after = reconcileRows(before, [track('a'), track('b'), track('c')], authoritative: true);
    // Existing slots retain their IDs; newly discovered rows receive their
    // exact provider URL as the presentation ID, not an incoming fixture ID.
    expect(after.map((row) => row['name']), ['a', 'b', 'c']);
    expect(after.map((row) => row['presentation_id']), [
      'a',
      'https://example.test/b',
      'c',
    ]);
    final refreshed = reconcileRows(after, [
      track('a'), track('b'), track('c'),
    ], authoritative: true);
    expect(refreshed.map((row) => row['presentation_id']),
        after.map((row) => row['presentation_id']));
  });
  test('sparse updates preserve metadata and existing row positions', () {
    final before = [
      {'name': 'First', 'kind': 'track', 'duration_ms': 1000,
        'links': {'YM': 'https://music.youtube.com/watch?v=one'},
        'presentation_id': 'first'},
      {'name': 'Second', 'kind': 'track',
        'links': {'YM': 'https://music.youtube.com/watch?v=two'},
        'presentation_id': 'second'},
    ];
    final after = [
      {'name': 'Second', 'kind': 'track',
        'links': {'YM': 'https://music.youtube.com/watch?v=two'}},
      {'name': 'First', 'kind': 'track',
        'links': {'YM': 'https://music.youtube.com/watch?v=one',
          'Spotify': 'https://open.spotify.com/track/one'}},
      {'name': 'Third', 'kind': 'track',
        'links': {'YM': 'https://music.youtube.com/watch?v=three'}},
    ];
    final rows = reconcileRows(before, after);
    expect(rows.map((row) => row['name']), ['First', 'Second', 'Third']);
    expect(rows.first['duration_ms'], 1000);
    expect(rows.first['presentation_id'], 'first');
    expect((rows.first['links'] as Map).keys, containsAll(['YM', 'Spotify']));
  });
}
