import 'dart:convert';
import 'dart:io';
import 'package:tunehub_core/src/infrastructure/providers/youtube_page.dart';
import 'package:test/test.dart';
import 'package:tunehub_core/tunehub_core.dart';

void main() {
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
