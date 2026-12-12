import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:tunehub_core/src/infrastructure/providers/providers.dart' show parseYtMusicHit;
import 'package:tunehub_core/tunehub_core.dart';

void main() {
  test(
    'SoundCloud paginates directly and exposes profiles without merging homonyms',
    () async {
      final seen = <String>[];
      const image = 'https://i1.sndcdn.com/artworks-fixture.jpg';
      final sc = SoundCloudProvider(
        client: MockClient((request) async {
          final uri = request.url;
          seen.add(uri.path);
          if (uri.host == 'soundcloud.com') {
            return http.Response(
              '<script src="https://a-v2.sndcdn.com/public.js"></script>',
              200,
            );
          }
          if (uri.host == 'a-v2.sndcdn.com') {
            return http.Response(
              'client_id:"abcdefghijklmnopqrstuvwxyzABCDEF"',
              200,
            );
          }
          if (uri.path != '/search/users')
            return http.Response('{"collection":[]}', 200);
          final query = uri.queryParameters['q'];
          if (uri.queryParameters['offset'] == null) {
            return http.Response(
              jsonEncode({
                'collection': [],
                'next_href':
                    'https://api-v2.soundcloud.com/search/users?offset=30',
              }),
              200,
            );
          }
          return http.Response(
            jsonEncode({
              'collection': [
                {
                  'id': 42,
                  'kind': 'user',
                  'username': 'ShahinNajafi',
                  'full_name': 'شاهین نجفی',
                  'followers_count': 800,
                  'permalink_url': 'https://soundcloud.com/shahinnajafimusic',
                  'avatar_url': image,
                },
              ],
              'query': query,
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      final engine = UnifiedMusicSearch(providers: [sc]);
      addTearDown(engine.close);
      for (final query in ['Shahin Najafi', 'شاهین نجفی', 'ShahinNajafi']) {
        final result = await engine.search(query);
        expect(result.providers.keys, ['SC']);
        expect(
          result.items(MusicKind.artist),
          hasLength(1),
          reason: '$query ${result.providers} $seen',
        );
        final artist = result.items(MusicKind.artist).single;
        expect(artist.links, {
          'SC': 'https://soundcloud.com/shahinnajafimusic',
        });
        expect(artist.source['artwork']['SC'].single['url'], image);
        expect(artist.source['candidate'], true);
      }
      expect(
        seen.where((path) => path == '/search/users').length,
        inInclusiveRange(6, 7),
      );
    },
  );

  test(
    'release classification and artwork survive normalization without conflating editions',
    () {
      final ym =
          parseYtMusicHit(
            {
              'browseId': 'MPREsingle',
              'title': 'Song',
              'type': 'Single',
              'artists': [
                {'name': 'Artist'},
              ],
              'thumbnails': [
                {'url': 'https://example.test/cover', 'width': 128},
              ],
            },
            'albums',
            0,
          )!;
      final spotify = ym.copyWith(
        platform: 'Spotify',
        id: 'single',
        url: 'https://open.spotify.com/album/single',
        rawReleaseType: 'SINGLE',
      );
      final sc = ym.copyWith(
        platform: 'SC',
        id: 'ep',
        url: 'https://soundcloud.com/artist/sets/song-ep',
        rawReleaseType: 'ep',
      );
      final y = ym.copyWith(
        platform: 'Y',
        id: 'playlist',
        url: 'https://www.youtube.com/playlist?list=public',
        rawReleaseType: 'playlist',
      );
      final rows = mergeHits([ym, spotify, sc, y], 'Song')['albums']!;
      expect(
        rows.map((row) => row['release_type']),
        unorderedEquals(['single', 'ep', 'playlist']),
      );
      final single = rows.singleWhere((row) => row['release_type'] == 'single');
      expect(single['raw_release_types'], {
        'YM': 'Single',
        'Spotify': 'SINGLE',
      });
      final roundTrip = MusicItem.fromRow(
        MusicKind.album,
        jsonDecode(jsonEncode(single)) as Json,
      );
      expect(roundTrip.releaseType, ReleaseType.single);
      expect(roundTrip.source['artwork']['YM'].single['width'], 128);
      expect(
        MusicItem.fromRow(MusicKind.album, {'name': 'Old entry'}).releaseType,
        ReleaseType.unknown,
      );
    },
  );
}
