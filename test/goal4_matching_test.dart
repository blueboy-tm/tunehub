import 'dart:convert';
import 'dart:io';
import 'package:tunehub_core/src/infrastructure/providers/youtube_page.dart';
import 'package:test/test.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_core/src/domain/matching.dart' show describeRows;

void main() {
  test('presentation source facts expose reported duration and release count', () {
    const song = Hit(kind: 'tracks', platform: 'Spotify', id: 'song',
        title: 'Song', url: 'https://example.test/song',
        durationMs: 123000, releaseDate: '2024-03');
    const release = Hit(kind: 'albums', platform: 'Spotify', id: 'album',
        title: 'Album', url: 'https://example.test/album',
        releaseMetadata: {'totalTracks': 12}, rawReleaseType: 'album');
    const missing = Hit(kind: 'tracks', platform: 'Spotify', id: 'unknown',
        title: 'Unknown', url: 'https://example.test/unknown', durationMs: 0);
    final hits = [song, release, missing];
    final rows = <String, List<Json>>{
      'artists': [],
      'tracks': [
        for (final hit in [song, missing])
          {'name': hit.title, 'links': {hit.platform: hit.url}},
      ],
      'albums': [{'name': release.title, 'links': {release.platform: release.url}}],
    };
    describeRows(rows, hits, 'fixture');
    final songFacts = rows['tracks']!.first['source_rows'][song.url] as Map;
    final missingFacts = rows['tracks']!.last['source_rows'][missing.url] as Map;
    final releaseFacts = rows['albums']!.single['source_rows'][release.url] as Map;
    expect(songFacts['duration_ms'], 123000);
    expect(songFacts['release_date'], '2024-03');
    expect(releaseFacts['totalTracks'], 12);
    expect(missingFacts.containsKey('duration_ms'), isFalse);
    expect(missingFacts.containsKey('release_date'), isFalse);
  });

  test(
    'discovery keeps two independent homonyms visible until catalog proof exists',
    () {
      const original = Hit(
        kind: 'artists',
        platform: 'YM',
        id: 'a',
        title: 'Echo',
        url: 'https://example.test/a',
      );
      final other = original.copyWith(
        platform: 'Spotify',
        id: 'b',
        url: 'https://example.test/b',
      );
      final rows =
          mergeHits(
            [original, other],
            'Echo',
            showDirectProfiles: true,
          )['artists']!;
      expect(rows, hasLength(2));
      expect(rows.every((row) => (row['links'] as Map).length == 1), true);
    },
  );
  test(
    'observed YouTube card remains a candidate without an independent identity',
    () {
      final rows =
          jsonDecode(
                File('fixtures/goal4_youtube_search.json').readAsStringSync(),
              )
              as List;
      final hits = rows.map((r) => Hit.fromJson(Json.from(r))).toList();
      final items =
          mergeHits(
            hits,
            'Linkin Park Numb',
            showDirectProfiles: true,
          )['tracks']!;
      expect(items.single['name'], 'Numb');
      expect(items.single['candidate'], true);
      expect(
        mergeHits(
          hits,
          'Another Artist Numb',
          showDirectProfiles: true,
        )['tracks'],
        isEmpty,
      );
    },
  );
  test(
    'playlist validation accepts observed public user lists and rejects malformed IDs',
    () {
      expect(
        validYouTubePlaylistId('PLI6kLIhBBwmTd0LTuq3bDtWiEwHI9anQl'),
        true,
      );
      expect(validYouTubePlaylistId('123/../../etc'), false);
      expect(validYouTubePlaylistId(''), false);
    },
  );
  test('a shared video cannot bridge conflicting recording codes', () {
    const ym = Hit(
      kind: 'tracks',
      platform: 'YM',
      id: '12345678901',
      title: 'Song',
      url: 'https://music.youtube.com/watch?v=12345678901',
      youtubeId: '12345678901',
      artists: ['Artist'],
      durationMs: 200000,
    );
    final youtube = ym.copyWith(
      platform: 'Y',
      url: 'https://www.youtube.com/watch?v=12345678901',
      isrc: 'CODE-A',
    );
    final sc = ym.copyWith(
      platform: 'SC',
      id: 'other',
      url: 'https://soundcloud.com/example/song',
      youtubeId: '',
      isrc: 'CODE-B',
    );
    for (final order in [
      [ym, youtube, sc],
      [sc, youtube, ym],
      [youtube, sc, ym],
    ]) {
      final strict =
          mergeHits(order, 'Song', strictRecordings: true)['tracks']!;
      expect(strict, hasLength(2));
      expect(
        strict.any(
          (row) =>
              (row['links'] as Map).containsKey('Y') &&
              (row['links'] as Map).containsKey('SC'),
        ),
        isFalse,
      );
    }
  });

  test('sparse duplicate artwork observations retain measured dimensions', () {
    const hit = Hit(
      kind: 'tracks',
      platform: 'SC',
      id: 'track',
      title: 'Song',
      url: 'https://example.test/a',
      artists: ['Artist'],
      artwork: [
        {'url': 'https://example.test/img', 'width': 500, 'height': 500},
      ],
    );
    final sparse = hit.copyWith(
      artwork: [
        {'url': 'https://example.test/img'},
      ],
    );
    final rows = mergeHits([hit, sparse], 'Song')['tracks']!;
    expect(rows.single['artwork']['SC'].single['width'], 500);
  });
}
