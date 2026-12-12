import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:test/test.dart';
import 'package:tunehub_core/tunehub_core.dart';
import 'package:ytmusicapi_dart/parsers/i18n.dart';
import 'package:ytmusicapi_dart/ytmusicapi_dart.dart';

void main() {
  const artistId = 'UCabcdefghijklmnopqrstuv';
  const discographyId = 'MPAD$artistId';
  const albumId = 'MPREb_example';

  test('the artist parser can expose a discography ID without params', () {
    final artist = Parser('en').parseChannelContents([
      {
        'musicCarouselShelfRenderer': {
          'header': {
            'musicCarouselShelfBasicHeaderRenderer': {
              'title': {
                'runs': [
                  {
                    'text': 'Singles & EPs',
                    'navigationEndpoint': {
                      'browseEndpoint': {'browseId': discographyId},
                    },
                  },
                ],
              },
            },
          },
          'contents': [],
        },
      },
    ]);
    final section = artist['singles'] as Map;
    expect(section['browseId'], discographyId);
    expect(section['params'], isNull);
  });

  test(
    'raw browse sends a standalone grid ID without params; album APIs reject it',
    () async {
      final requests = <Map>[];
      final session = Dio();
      addTearDown(() => session.close(force: true));
      session.interceptors.add(
        InterceptorsWrapper(
          onRequest: (request, handler) {
            if (request.method == 'GET') {
              handler.resolve(
                Response(
                  requestOptions: request,
                  statusCode: 200,
                  data: utf8.encode('ytcfg.set({"VISITOR_DATA":"fixture"});'),
                ),
              );
              return;
            }
            expect(request.method, 'POST');
            requests.add(Map.of(request.data as Map));
            handler.resolve(
              Response(
                requestOptions: request,
                statusCode: 200,
                data: utf8.encode(
                  jsonEncode({
                    'contents': {
                      'singleColumnBrowseResultsRenderer': {
                        'tabs': [
                          {
                            'tabRenderer': {
                              'content': {
                                'sectionListRenderer': {
                                  'contents': [
                                    {
                                      'gridRenderer': {
                                        'items': [
                                          {
                                            'musicTwoRowItemRenderer': {
                                              'navigationEndpoint': {
                                                'browseEndpoint': {
                                                  'browseId': albumId,
                                                },
                                              },
                                            },
                                          },
                                        ],
                                      },
                                    },
                                  ],
                                },
                              },
                            },
                          },
                        ],
                      },
                    },
                  }),
                ),
              ),
            );
          },
        ),
      );
      final client = await YTMusic.create(requestsSession: session);
      final response = await client.sendRequest('browse', {
        'browseId': discographyId,
      });
      final singleColumn =
          response['contents']['singleColumnBrowseResultsRenderer'];
      final grid =
          singleColumn['tabs'][0]['tabRenderer']['content']['sectionListRenderer']['contents'][0]['gridRenderer'];
      expect(
        grid['items'][0]['musicTwoRowItemRenderer']['navigationEndpoint']['browseEndpoint']['browseId'],
        albumId,
      );
      expect(requests.single['browseId'], discographyId);
      expect(requests.single.containsKey('params'), isFalse);
      await expectLater(client.getAlbum(discographyId), throwsException);
      final adapter = YouTubeMusicProvider();
      addTearDown(adapter.close);
      const url = 'https://music.youtube.com/browse/$discographyId';
      await expectLater(
        adapter.fetchDetail(
          MusicItem(kind: MusicKind.album, name: 'Singles', links: {'YM': url}),
          url,
          const DetailOptions(),
        ),
        throwsArgumentError,
      );
      expect(requests, hasLength(1));
    },
  );
}
