import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:tunehub_core/tunehub_core.dart';

String embed({required bool anonymous}) =>
    '<script id="__NEXT_DATA__">${jsonEncode({
      'props': {
        'pageProps': {
          'state': {
            'settings': {
              'session': {'accessToken': 'fixture-only', 'accessTokenExpirationTimestampMs': 9999999999999, 'isAnonymous': anonymous},
            },
          },
        },
      },
    })}</script>';

void main() {
  test(
    'SoundCloud changed web script format and foreign script fail closed',
    () async {
      final hosts = <String>[];
      final p = SoundCloudProvider(
        client: MockClient((r) async {
          hosts.add(r.url.host);
          if (r.url.host == 'soundcloud.com')
            return http.Response(
              '<script src="https://foreign.example/bad.js"></script><script src="https://a-v2.sndcdn.com/public.js"></script>',
              200,
            );
          if (r.url.host == 'a-v2.sndcdn.com')
            return http.Response('new unknown web bootstrap shape', 200);
          fail('unexpected downstream access');
        }),
      );
      addTearDown(p.close);
      await expectLater(
        p.searchIdentity(MusicKind.track, 'Fixture'),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('public web client ID not found'),
          ),
        ),
      );
      expect(hosts, ['soundcloud.com', 'a-v2.sndcdn.com']);
    },
  );
  test(
    'Spotify changed embed session cannot impersonate anonymous metadata access',
    () async {
      for (final body in ['<html>new layout</html>', embed(anonymous: false)]) {
        var calls = 0;
        final p = SpotifyProvider(
          client: MockClient((r) async {
            calls++;
            expect(r.url.host, 'open.spotify.com');
            return http.Response(body, 200);
          }),
        );
        try {
          await expectLater(
            p.searchIdentity(MusicKind.track, 'Fixture'),
            throwsA(isA<StateError>()),
          );
          expect(
            calls,
            1,
            reason: 'no partner request after invalid anonymous session',
          );
        } finally {
          p.close();
        }
      }
    },
  );
  test(
    'Spotify HTTP 200 with changed search response must not silently produce empty search',
    () async {
      final hosts = <String>[];
      final p = SpotifyProvider(
        client: MockClient((r) async {
          hosts.add(r.url.host);
          return r.url.host == 'open.spotify.com'
              ? http.Response(embed(anonymous: true), 200)
              : http.Response('{"data":{"newUnknownSearch":[]}}', 200);
        }),
      );
      addTearDown(p.close);
      await expectLater(
        p.searchIdentity(MusicKind.track, 'Fixture'),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('searchV2 missing'),
          ),
        ),
      );
      expect(hosts, ['open.spotify.com', 'api-partner.spotify.com']);
    },
  );
}
