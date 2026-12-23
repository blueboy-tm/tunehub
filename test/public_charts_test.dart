import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:tunehub_core/tunehub_core.dart';

void main() {
  test(
    'regional chart returns original source order, keyless and exact country',
    () async {
      var calls = 0;
      final chart = PublicMusicCharts(
        clientFactory:
            () => MockClient((r) async {
              calls++;
              expect(r.url.host, 'rss.marketingtools.apple.com');
              expect(r.url.path, '/api/v2/tr/music/most-played/25/songs.json');
              expect(r.url.hasQuery, isFalse);
              expect(
                r.headers.keys.map((s) => s.toLowerCase()),
                isNot(contains('authorization')),
              );
              return http.Response(
                jsonEncode({
                  'feed': {
                    'country': 'tr',
                    'updated': 'fixture date',
                    'results': [
                      {
                        'id': '1',
                        'name': 'A',
                        'artistName': 'Artist',
                        'url': 'https://music.apple.com/tr/album/fixture',
                      },
                      {'id': '1', 'name': 'Duplicate', 'artistName': 'Artist'},
                      {
                        'id': '2',
                        'name': 'B',
                        'artistName': 'Artist',
                        'url': 'https://evil.test/track',
                      },
                    ],
                  },
                }),
                200,
              );
            }),
      );
      final result = await chart.fetch('tr');
      expect(result!.source, ChartSource.appleMusic);
      expect(result.region, 'TR');
      expect(result.items.map((x) => x.rank), [1, 3]);
      expect(result.items.last.page, isNull);
      expect(await chart.fetch('TR'), same(result));
      expect(calls, 1);
    },
  );
  test(
    'missing or mismatched country does not fabricate a regional chart',
    () async {
      final chart = PublicMusicCharts(
        clientFactory:
            () => MockClient(
              (_) async => http.Response(
                jsonEncode({
                  'feed': {'country': 'us', 'results': []},
                }),
                200,
              ),
            ),
      );
      expect(await chart.fetch('IR'), isNull);
      expect(await chart.fetch('https://example.test'), isNull);
    },
  );
  test('global source is explicitly ListenBrainz weekly community', () async {
    final chart = PublicMusicCharts(
      clientFactory:
          () => MockClient((r) async {
            expect(r.url.host, 'api.listenbrainz.org');
            expect(r.url.queryParameters['range'], 'week');
            return http.Response(
              jsonEncode({
                'payload': {
                  'range': 'week',
                  'last_updated': 1700000000,
                  'recordings': [
                    {
                      'recording_mbid': '00000000-0000-0000-0000-000000000001',
                      'track_name': 'Track',
                      'artist_name': 'Artist',
                    },
                  ],
                },
              }),
              200,
            );
          }),
    );
    final result = await chart.fetch('GLOBAL');
    expect(result!.source, ChartSource.listenBrainz);
    expect(result.items.single.title, 'Track');
  });
  test(
    'search contributes less than real artist taste, cannot create taste alone',
    () {
      final song = MusicItem(
        kind: MusicKind.track,
        name: 'Track',
        artists: const ['Artist'],
        links: {},
      );
      expect(personalRecommendation(song, {}, ['Track']), isNull);
      final base = personalRecommendation(song, {'artist': 3}, [])!;
      final withQuery =
          personalRecommendation(song, {'artist': 3}, ['Artist'])!;
      expect(withQuery.score - base.score, closeTo(.03, .0001));
    },
  );
}
