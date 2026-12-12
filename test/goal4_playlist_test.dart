import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:tunehub_core/tunehub_core.dart';

void main() {
  test(
    'direct playlist card capture preserves ordered slots and consumes buffered pages offline',
    () async {
      final raw = jsonDecode(
        File('fixtures/goal4_youtube_playlist.json').readAsStringSync(),
      );
      final cards =
          raw['contents']['twoColumnBrowseResultsRenderer']['tabs'][0]['tabRenderer']['content']['sectionListRenderer']['contents'][0]['itemSectionRenderer']['contents']
              as List;
      final wrong = jsonDecode(jsonEncode(cards.first));
      wrong['lockupViewModel']['rendererContext']['commandContext']['onTap']['innertubeCommand']['watchEndpoint']['playlistId'] =
          'another-list';
      final repeated = jsonDecode(jsonEncode(cards.first));
      repeated['lockupViewModel']['rendererContext']['commandContext']['onTap']['innertubeCommand']['watchEndpoint']['index'] =
          2;
      cards.addAll([
        repeated,
        wrong,
        {
          'continuationItemRenderer': {
            'continuationEndpoint': {
              'continuationCommand': {'token': 'fixture-token'},
            },
          },
        },
      ]);
      var requests = 0;
      final provider = YouTubeProvider(
        webClientFactory:
            () => MockClient((request) async {
              requests++;
              if (request.method == 'POST') {
                expect(
                  jsonDecode(request.body)['continuation'],
                  'fixture-token',
                );
                final next = jsonDecode(jsonEncode(cards[1]));
                next['lockupViewModel']['rendererContext']['commandContext']['onTap']['innertubeCommand']['watchEndpoint']['index'] =
                    3;
                return http.Response(
                  jsonEncode({
                    'onResponseReceivedActions': [
                      {
                        'appendContinuationItemsAction': {
                          'continuationItems': [next],
                        },
                      },
                    ],
                  }),
                  200,
                  headers: {'content-type': 'application/json; charset=utf-8'},
                );
              }
              return http.Response(
                '<script>var ytInitialData = ${jsonEncode(raw)};</script><script>ytcfg.set({"INNERTUBE_CONTEXT":{"client":{"clientName":"WEB","clientVersion":"fixture"}}});</script>',
                200,
                headers: {'content-type': 'text/html; charset=utf-8'},
              );
            }),
      );
      const url =
          'https://www.youtube.com/playlist?list=PLI6kLIhBBwmTd0LTuq3bDtWiEwHI9anQl';
      final item = MusicItem(
        kind: MusicKind.album,
        name: 'Portishead - Dummy (Full Album)',
        links: {'Y': url},
      );
      final first = await provider.fetchDetail(
        item,
        url,
        const DetailOptions(trackLimit: 1),
      );
      expect(first.root.releaseType, ReleaseType.playlist);
      expect(first.children.single.title, 'Mysterons');
      expect(first.children.single.durationMs, 306000);
      expect(first.children.single.artists, ['Portishead']);
      final more = await provider.extendDetail(
        item,
        url,
        const DetailOptions(trackLimit: 3),
        first,
      );
      expect(requests, 1);
      expect(more.children.map((h) => h.title), [
        'Mysterons',
        'Sour Times',
        'Mysterons',
      ]);
      final last = await provider.extendDetail(
        item,
        url,
        const DetailOptions(trackLimit: 6),
        more,
      );
      expect(requests, 2);
      expect(last.children.map((h) => h.title), [
        'Mysterons',
        'Sour Times',
        'Mysterons',
        'Sour Times',
      ]);
      expect(last.catalogState['playlist_slots']!.exhausted, isTrue);
    },
  );
}
