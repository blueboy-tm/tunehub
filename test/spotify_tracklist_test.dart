import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:tunehub_core/src/infrastructure/network/request_telemetry.dart';

void main() {
  const albumId = '4osMwbaDExywj0KXHkTubG';
  const albumUrl = 'https://open.spotify.com/album/$albumId';
  final item = MusicItem(kind: MusicKind.album, name: 'Parvaz');

  test('Spotify stops album hash fallback after a rate limit', () async {
    var requests = 0;
    final provider = SpotifyProvider(
      client: MockClient((request) async {
        if (request.url.host == 'open.spotify.com') {
          return http.Response(
            '<script id="__NEXT_DATA__">{"props":{"pageProps":{"state":'
            '{"settings":{"session":{"accessToken":"fixture",'
            '"accessTokenExpirationTimestampMs":9999999999999,'
            '"isAnonymous":true}}}}}}</script>',
            200,
          );
        }
        requests++;
        return http.Response('', 429);
      }),
    );
    addTearDown(provider.close);
    final metrics = RequestTelemetry();
    await expectLater(
      metrics.measure(
        () => provider.fetchDetail(item, albumUrl, const DetailOptions()),
      ),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('429'),
        ),
      ),
    );
    expect(requests, 1);
    expect(metrics.toJson(), {
      'adapter_http_requests': 2,
      'adapter_http_retries': 0,
      'sdk_http_requests': 0,
    });
  });

  test(
    'Spotify track detail reads split credits from the observed response',
    () async {
      final fixture =
          File('fixtures/spotify_track_public_credits.json').readAsStringSync();
      final provider = SpotifyProvider(
        client: MockClient((request) async {
          if (request.url.host == 'open.spotify.com') {
            return http.Response(
              '<script id="__NEXT_DATA__">{"props":{"pageProps":{"state":'
              '{"settings":{"session":{"accessToken":"fixture",'
              '"accessTokenExpirationTimestampMs":9999999999999,'
              '"isAnonymous":true}}}}}}</script>',
              200,
            );
          }
          expect(request.url.queryParameters['operationName'], 'getTrack');
          return http.Response(fixture, 200);
        }),
      );
      addTearDown(provider.close);
      final result = await provider.fetchDetail(
        MusicItem(kind: MusicKind.track, name: 'Aghaz Injast'),
        'https://open.spotify.com/track/7IQx3bMB3zDDYllOzEbWQl',
        const DetailOptions(),
      );

      expect(result.root.artists, ['Reza Pishro']);
      expect(result.root.artistIds, {'Reza Pishro': '0u4qrFczDmAsJesHPgbnru'});
      expect(result.children.map((hit) => hit.kind), ['artists', 'albums']);
      expect(
        result.children.last.url,
        'https://open.spotify.com/album/13wZC5pAixcNW3MhnvZPne',
      );
    },
  );

  for (final repeated in [false, true]) {
    test(
      'Spotify tracklist handles ${repeated ? 'a repeated' : 'a short'} page',
      () async {
        final offsets = <int>[];
        final provider = SpotifyProvider(
          client: MockClient((request) async {
            if (request.url.host == 'open.spotify.com') {
              return http.Response(
                '<script id="__NEXT_DATA__">{"props":{"pageProps":{"state":'
                '{"settings":{"session":{"accessToken":"fixture",'
                '"accessTokenExpirationTimestampMs":9999999999999,'
                '"isAnonymous":true}}}}}}</script>',
                200,
              );
            }
            final vars =
                jsonDecode(request.url.queryParameters['variables']!) as Map;
            final offset = vars['offset'] as int;
            offsets.add(offset);
            final start = repeated ? 0 : offset;
            return http.Response(
              jsonEncode({
                'data': {
                  'albumUnion': {
                    'uri': 'spotify:album:$albumId',
                    'name': 'Parvaz',
                    'tracksV2': {
                      if (repeated) 'totalCount': 15,
                      'items': [
                        for (
                          var index = start;
                          index < (start + 2).clamp(0, 5);
                          index++
                        )
                          {
                            'track': {
                              'uri':
                                  'spotify:track:${index.toString().padLeft(22, '0')}',
                              'name': 'Fixture track $index',
                            },
                          },
                      ],
                    },
                  },
                },
              }),
              200,
            );
          }),
        );
        addTearDown(provider.close);

        final detail = await provider.fetchDetail(
          item,
          albumUrl,
          const DetailOptions(),
        );
        if (repeated) {
          expect(offsets, [0, 2]);
          expect(detail.children, hasLength(2));
          expect(detail.warnings['tracks'], contains('repeated'));
        } else {
          expect(offsets, [0, 2, 4, 5]);
          expect(
            detail.children.map((hit) => hit.title),
            List.generate(5, (index) => 'Fixture track $index'),
          );
          expect(detail.warnings, isEmpty);
        }
      },
    );
  }
}
