import 'package:flutter_test/flutter_test.dart';
import 'package:tunehub_app/features/discovery/domain/row_reconciliation.dart';

void main() {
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
